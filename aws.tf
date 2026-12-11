data "aws_availability_zones" "available" {}
data "aws_caller_identity" "current" {}

locals {
  name = "harbour"

  azs  = slice(data.aws_availability_zones.available.names, 0, 3)
  cidr = "10.0.0.0/16"

  container_name = "harbour-server"
  container_port = 8080

  tags = {
    Name = local.name
  }
}

resource "random_password" "db_password" {
  length           = 16
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# resource "aws_service_discovery_http_namespace" "this" {
#   name        = local.name
#   description = "CloudMap namespace for ${local.name}"
# }

resource "aws_iam_server_certificate" "self" {
  name             = "self_cert"
  certificate_body = file("cert.crt")
  private_key      = file("cert.key")

  lifecycle {
    create_before_destroy = true
  }
}

module "kms" {
  source  = "terraform-aws-modules/kms/aws"
  version = "~> 1.0"

  aliases               = ["efs/${local.name}"]
  description           = "EFS customer managed key"
  enable_default_policy = true

  tags = local.tags
}

module "vpc" {
  source = "terraform-aws-modules/vpc/aws"

  name = "${local.name}-vpc"
  cidr = local.cidr

  azs              = local.azs
  public_subnets   = [for k, v in local.azs : cidrsubnet(local.cidr, 8, k)]
  private_subnets  = [for k, v in local.azs : cidrsubnet(local.cidr, 8, k + 3)]
  database_subnets = [for k, v in local.azs : cidrsubnet(local.cidr, 8, k + 6)]

  create_database_subnet_group = true

  enable_nat_gateway = true
  single_nat_gateway = true

  tags = local.tags
}

module "db_security_group" {
  source = "terraform-aws-modules/security-group/aws"

  name        = local.name
  description = "Complete PostgreSQL example security group"
  vpc_id      = module.vpc.vpc_id

  ingress_rules = {
    postgres = {
      from_port   = 5432
      to_port     = 5432
      protocol    = "tcp"
      description = "PostgreSQL access from harbour container"

      referenced_security_group_id = module.ecs.services["harbour-server"].security_group_id
    }
  }

  egress_rules = {
    all = {
      ip_protocol = "-1"
      cidr_ipv4   = "0.0.0.0/0"
    }
  }

  tags = local.tags
}

module "db" {
  source = "terraform-aws-modules/rds/aws"

  identifier = "${local.name}-db"

  engine                   = "postgres"
  engine_version           = "18.3"
  engine_lifecycle_support = "open-source-rds-extended-support-disabled"
  family                   = "postgres18"
  major_engine_version     = "18"
  instance_class           = "db.t3.micro"

  allocated_storage = 5

  db_name             = "demodb"
  username            = "harbour"
  port                = "5432"
  password_wo         = random_password.db_password.result
  password_wo_version = 1

  manage_master_user_password = false

  multi_az               = false
  subnet_ids             = module.vpc.private_subnets
  db_subnet_group_name   = module.vpc.database_subnet_group
  vpc_security_group_ids = [module.db_security_group.id]

  maintenance_window              = "Mon:00:00-Mon:03:00"
  backup_window                   = "03:00-06:00"
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]
  create_cloudwatch_log_group     = true

  backup_retention_period = 1
  skip_final_snapshot     = true
  deletion_protection     = false

  parameters = [
    {
      name  = "autovacuum"
      value = 1
    },
    {
      name  = "client_encoding"
      value = "utf8"
    }
  ]

  tags = local.tags
}

module "elasticache" {
  source = "terraform-aws-modules/elasticache/aws"

  cluster_id               = "${local.name}-redis"
  create_cluster           = true
  create_replication_group = false

  engine_version = "7.1"
  node_type      = "cache.t4g.small"

  maintenance_window = "sun:05:00-sun:09:00"
  apply_immediately  = true

  # Security group
  vpc_id = module.vpc.vpc_id
  security_group_rules = {
    ingress_vpc = {
      # Default type is `ingress`
      # Default port is based on the default engine port
      description = "Redis access from harbour container"

      referenced_security_group_id = module.ecs.services["harbour-server"].security_group_id
    }
  }

  # Subnet Group
  subnet_group_name        = "${local.name}-redis"
  subnet_group_description = "${title(local.name)} Redis subnet group"
  subnet_ids               = module.vpc.private_subnets

  # Parameter Group
  create_parameter_group      = true
  parameter_group_name        = "${local.name}-redis"
  parameter_group_family      = "redis7"
  parameter_group_description = "${title(local.name)} Redis parameter group"
  parameters = [
    {
      name  = "latency-tracking"
      value = "yes"
    }
  ]

  tags = local.tags
}

module "alb" {
  source = "terraform-aws-modules/alb/aws"

  name = "${local.name}-alb"

  load_balancer_type = "application"

  vpc_id  = module.vpc.vpc_id
  subnets = module.vpc.public_subnets

  # Security Group
  security_group_ingress_rules = {
    all_https = {
      from_port   = 443
      to_port     = 443
      ip_protocol = "tcp"
      cidr_ipv4   = "0.0.0.0/0"
    }
  }
  security_group_egress_rules = {
    all = {
      ip_protocol = "-1"
      cidr_ipv4   = "10.0.0.0/16"
    }
  }

  listeners = {
    ex-https = {
      port            = 443
      protocol        = "HTTPS"
      ssl_policy      = "ELBSecurityPolicy-2016-08"
      certificate_arn = aws_iam_server_certificate.self.arn

      forward = {
        target_group_key = "ex-ecs"
      }

      rules = {
        ex-forward = {
          priority = 100
          actions = [
            {
              forward = {
                target_group_key = "ex-ecs"
              }
            }
          ]
          conditions = [
            {
              path_pattern = {
                values = ["/"]
              }
            }
          ]
        }
      }
    }
  }

  target_groups = {
    ex-ecs = {
      protocol_version                  = "GRPC"
      protocol                          = "HTTP"
      port                              = local.container_port
      target_type                       = "ip"
      deregistration_delay              = 5
      load_balancing_cross_zone_enabled = true

      health_check = {
        enabled             = true
        healthy_threshold   = 5
        interval            = 30
        matcher             = "0"
        path                = "/grpc.health.v1.Health/Check"
        port                = 8080
        protocol            = "HTTP"
        timeout             = 5
        unhealthy_threshold = 2
      }

      create_attachment = false
    }
  }

  enable_deletion_protection = false

  tags = local.tags
}

module "efs" {
  source = "terraform-aws-modules/efs/aws"

  # File system
  name           = "${local.name}-efs"
  creation_token = "${local.name}-token"
  encrypted      = true
  kms_key_arn    = module.kms.key_arn

  lifecycle_policy = {
    transition_to_ia = "AFTER_30_DAYS"
  }

  # File system policy
  attach_policy                      = true
  bypass_policy_lockout_safety_check = false
  policy_statements = {
    allow_mount = {
      sid     = "Example"
      actions = ["elasticfilesystem:ClientMount"]
      principals = [
        {
          type        = "AWS"
          identifiers = [data.aws_caller_identity.current.arn]
        }
      ]
    }
  }

  # Mount targets / security group
  mount_targets              = { for k, v in zipmap(local.azs, module.vpc.private_subnets) : k => { subnet_id = v } }
  security_group_description = "Example EFS security group"
  security_group_vpc_id      = module.vpc.vpc_id
  security_group_ingress_rules = {
    vpc_1 = {
      # relying on the defaults provided for EFS/NFS (2049/TCP + ingress)
      description = "NFS ingress from VPC private subnets"
      cidr_ipv4   = module.vpc.private_subnets_cidr_blocks[0]
    }
    vpc_2 = {
      # relying on the defaults provided for EFS/NFS (2049/TCP + ingress)
      description = "NFS ingress from VPC private subnets"
      cidr_ipv4   = module.vpc.private_subnets_cidr_blocks[1]
    }
    vpc_3 = {
      # relying on the defaults provided for EFS/NFS (2049/TCP + ingress)
      description = "NFS ingress from VPC private subnets"
      cidr_ipv4   = module.vpc.private_subnets_cidr_blocks[2]
    }
  }

  # Access point(s)
  access_points = {
    uploads = {
      name = "uploads"

      posix_user = {
        gid = 1000
        uid = 1000
      }

      root_directory = {
        path = "/uploads"

        creation_info = {
          owner_gid   = 1000
          owner_uid   = 1000
          permissions = "755"
        }
      }
    }
  }

  # Backup policy
  enable_backup_policy = true

  tags = local.tags
}

module "ecs" {
  source = "terraform-aws-modules/ecs/aws"

  cluster_name = "${local.name}-ecs-cluster"

  cluster_configuration = {
    execute_command_configuration = {
      logging = "OVERRIDE"
      log_configuration = {
        cloud_watch_log_group_name = "/aws/ecs/aws-ec2"
      }
    }
  }

  # Cluster capacity providers
  cluster_capacity_providers = ["FARGATE", "FARGATE_SPOT"]
  default_capacity_provider_strategy = {
    FARGATE = {
      weight = 50
      base   = 20
    }
    FARGATE_SPOT = {
      weight = 50
    }
  }

  services = {
    harbour-server = {
      cpu    = 512
      memory = 1024

      container_definitions = {
        (local.container_name) = {
          cpu       = 512
          memory    = 1024
          essential = true
          image     = var.harbour_image

          # healthCheck = {
          #   command = ["CMD-SHELL", "/harbour healthcheck http://localhost:8080 || exit 1"]
          # }

          portMappings = [
            {
              name          = local.container_name
              containerPort = local.container_port
              hostPort      = local.container_port
              protocol      = "tcp"
            }
          ]

          mountPoints = [
            {
              sourceVolume  = "uploads"
              containerPath = "/srv/www"
              readOnly      = false
            }
          ]

          environment = [
            { name = "TIMEZONE", value = "Asia/Kuala_Lumpur" },
            { name = "ENVIRONMENT", value = "production" },
            { name = "DATABASE_HOST", value = nonsensitive(module.db.db_instance_address) },
            { name = "DATABASE_PORT", value = nonsensitive(module.db.db_instance_port) },
            { name = "DATABASE_NAME", value = nonsensitive(module.db.db_instance_name) },
            { name = "DATABASE_USER", value = nonsensitive(module.db.db_instance_username) },
            { name = "DATABASE_PASSWORD", value = nonsensitive(random_password.db_password.result) },
            { name = "DATABASE_SSL_MODE", value = "require" },
            { name = "REDIS_HOST", value = module.elasticache.cluster_cache_nodes[0].address },
            { name = "REDIS_PORT", value = module.elasticache.cluster_cache_nodes[0].port },
            { name = "OTEL_ENABLED", value = "true" },
            { name = "OTEL_LOG_LEVEL", value = "development" },
            { name = "JWT_ACCESS_ENCRYPT_KEY", value = nonsensitive(var.jwt_encrypt_key.access) },
            { name = "JWT_ACCESS_EXPIRE_SECONDS", value = "900" },
            { name = "JWT_REFRESH_ENCRYPT_KEY", value = nonsensitive(var.jwt_encrypt_key.refresh) },
            { name = "JWT_REFRESH_EXPIRE_SECONDS", value = "604800" },
            { name = "FILESTORE_TYPE", value = "local" },
            { name = "FILESTORE_FILEPATH", value = "/srv/www" },
            { name = "SMTP_HOST", value = var.smtp.host },
            { name = "SMTP_PORT", value = var.smtp.port },
            { name = "SMTP_FROM_NAME", value = var.smtp.from_name },
            { name = "SMTP_FROM_MAIL", value = var.smtp.from_mail },
            { name = "SMTP_AUTHENTICATION_MODE", value = "basic" },
            { name = "SMTP_USERNAME", value = nonsensitive(var.smtp_auth.username) },
            { name = "SMTP_PASSWORD", value = nonsensitive(var.smtp_auth.password) },
            { name = "SMTP_HEADERS", value = join(";", [for key, value in var.smtp.headers : "${key}: ${value}"]) },
          ]

          readonlyRootFilesystem = true

          memoryReservation = 100
        }
      }

      volume = {
        uploads = {
          name = "uploads"

          efs_volume_configuration = {
            file_system_id     = module.efs.id
            transit_encryption = "ENABLED"

            authorization_config = {
              access_point_id = module.efs.access_points["uploads"].id
              iam             = "ENABLED"
            }
          }
        }
      }

      # service_connect_configuration = {
      #   namespace = aws_service_discovery_http_namespace.this.arn
      #   service = [{
      #     client_alias = {
      #       port     = local.container_port
      #       dns_name = local.container_name
      #     }
      #     port_name      = local.container_name
      #     discovery_name = local.container_name
      #   }]
      # }

      load_balancer = {
        service = {
          target_group_arn = module.alb.target_groups["ex-ecs"].arn
          container_name   = local.container_name
          container_port   = local.container_port
        }
      }

      tasks_iam_role_name                 = "${local.name}-tasks"
      tasks_iam_role_description          = "Example tasks IAM role for ${local.name}"
      tasks_iam_role_max_session_duration = 7200

      tasks_iam_role_policies = {
        TaskExecution = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
      }
      tasks_iam_role_statements = [
        {
          actions = [
            "elasticfilesystem:ClientMount",
            "elasticfilesystem:ClientWrite",
            "elasticfilesystem:ClientRootAccess"
          ]
          resources = [module.efs.arn]
        }
      ]

      vpc_id                        = module.vpc.vpc_id
      subnet_ids                    = module.vpc.private_subnets
      availability_zone_rebalancing = "ENABLED"

      security_group_ingress_rules = {
        alb_3000 = {
          description                  = "Service port"
          from_port                    = 8080
          ip_protocol                  = "tcp"
          referenced_security_group_id = module.alb.security_group_id
        }
      }
      security_group_egress_rules = {
        all = {
          ip_protocol = "-1"
          cidr_ipv4   = "0.0.0.0/0"
        }
      }
    }
  }

  tags = local.tags
}

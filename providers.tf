terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5"
    }

    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = ">= 5"
    }
  }

  required_version = ">= 1.15"
}

provider "aws" {
  region = var.aws_region
}

provider "cloudflare" {
}

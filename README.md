Harbour - Terraform Configuration
=================================

Terraform configuration to deploy harbour-server on AWS with ECS.

<small>This project is part of a final year project prototype for a port management and information system (PMIS).</small>

## Prerequisite

- [AWS](https://signin.aws.amazon.com) account with access to ECS & Fargate, VPC, ELB, SSH
- [Cloudflare](https://dash.cloudflare.com/login) account and registered domains 
  - With an API token with `Zone DNS` read and write and `SSL and Certificates` read and write permissions.
- [Terraform](https://developer.hashicorp.com/terraform/install)

Generate SSL certs, `cert.crt` and `cert.key`, by following this guide https://developers.cloudflare.com/ssl/origin-configuration/authenticated-origin-pull/aws-alb-integration/.

Configure the variables into a `terraform.tfvars` file. See [`terraform.defaults.tfvars`](terraform.defaults.tfvars) as the template for the variables.

> As of now, Cloudflare have not implemented a way to configure gRPC settings in terraform so manual setup is required.
> Go to `Domain` > `Network` > enable `gRPC`

## Usage

1. Login to AWS cli with `aws login`.
2. Apply the terraform configuration.
   ```shell
   CLOUDFLARE_API_TOKEN=<your_cloudflare_api_token> terraform apply
   ```
3. Check the configuration and type `yes`.

The harbour server should be accessible at the hostname configured.

Destroy all created resources when done with 
```shell
CLOUDFLARE_API_TOKEN=<your_cloudflare_api_token> terraform destroy
```

## License

This project is licensed under the [New BSD License](https://opensource.org/license/BSD-3-clause). See [LICENSE](LICENSE).

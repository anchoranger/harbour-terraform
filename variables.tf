variable "aws_region" {
  type    = string
  default = "ap-southeast-5"
}

variable "cloudflare_zone_id" {
  type = string
}

variable "hostname" {
  type = string
}

variable "harbour_image" {
  type = string
}

variable "jwt_encrypt_key" {
  type = object({
    access = string
    refresh = string
  })
  sensitive = true
}

variable "smtp" {
  type = object({
    host = string
    port = string
    from = object({
      name = string
      mail = string
    })
    headers = map(string)
  })
}

variable "smtp_auth" {
  type = object({
    username = string
    password = string
  })
  sensitive = true
}
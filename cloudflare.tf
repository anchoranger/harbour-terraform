resource "cloudflare_dns_record" "www" {
  zone_id = var.cloudflare_zone_id
  name    = var.hostname

  type    = "CNAME"
  content = module.alb.dns_name

  ttl = 3600
  proxied = true
  settings = {
    ipv4_only = true
    ipv6_only = true
  }
}

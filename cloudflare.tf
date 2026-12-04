resource "cloudflare_dns_record" "www" {
  zone_id = var.cloudflare_zone_id
  name    = var.hostname

  type    = "CNAME"
  content = module.alb.dns_name

  ttl = 1
  proxied = true
}

output "network_id" {
  description = "Overlay network ID"
  value       = docker_network.app_network.id
}

output "nginx_service_id" {
  description = "Nginx service ID"
  value       = docker_service.nginx.id
}

output "redis_service_id" {
  description = "Redis service ID"
  value       = docker_service.redis.id
}

output "consul_service_id" {
  description = "Consul service ID"
  value       = docker_service.consul.id
}

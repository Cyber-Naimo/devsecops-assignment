variable "network_name" {
  description = "Overlay network name"
  type        = string
  default     = "app-network"
}

# Images pinned to SHA256 digest — prevents supply chain attacks
# (pulling :latest could silently swap in a malicious image)
variable "nginx_image" {
  description = "Nginx Docker image (pinned)"
  type        = string
  default     = "nginx@sha256:8b1e78743a03dbb2c95171cc58639fef29abc8816598e27fb910ed2e621e589a"
}

variable "redis_image" {
  description = "Redis Docker image (pinned)"
  type        = string
  default     = "redis@sha256:6ab0b6e7381779332f97b8ca76193e45b0756f38d4c0dcda72dbb3c32061ab99"
}

variable "backend_image" {
  description = "Backend (httpd) Docker image (pinned)"
  type        = string
  default     = "httpd@sha256:f259fa15eefa1b7de28930d4ae12f90f1f15a6c0af307ce590511d747d826439"
}

variable "consul_image" {
  description = "Consul Docker image (pinned)"
  type        = string
  default     = "hashicorp/consul@sha256:fd737d7d84bd11e6d8e54d5ffc4af68d3411bc19d1e5c357c91539d18384da13"
}

variable "manager_ip" {
  description = "Docker Swarm manager IP"
  type        = string
  default     = "10.245.0.11"
}

variable "worker_ip" {
  description = "Docker Swarm worker IP"
  type        = string
  default     = "10.245.0.12"
}

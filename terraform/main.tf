terraform {
  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 3.0"
    }
  }
}

provider "docker" {
  host = "tcp://10.245.0.11:2376"
  # TLS handled via env vars: DOCKER_TLS_VERIFY=1 and DOCKER_CERT_PATH
}

# Overlay network
resource "docker_network" "app_network" {
  name       = var.network_name
  driver     = "overlay"
  attachable = true

  labels {
    label = "managed-by"
    value = "terraform"
  }
}

# Redis — non-root user, resource limits, health check, pinned image
resource "docker_service" "redis" {
  name = "redis"

  task_spec {
    container_spec {
      image = var.redis_image

      # Non-root: redis image has built-in 'redis' user (uid 999)
      user = "redis"

      healthcheck {
        test     = ["CMD", "redis-cli", "ping"]
        interval = "10s"
        timeout  = "5s"
        retries  = 3
      }

      labels {
        label = "app"
        value = "redis"
      }
    }

    resources {
      limits {
        nano_cpus    = 500000000  # 0.5 CPU
        memory_bytes = 268435456  # 256 MB
      }
      reservation {
        nano_cpus    = 100000000  # 0.1 CPU
        memory_bytes = 67108864   # 64 MB
      }
    }

    networks_advanced {
      name = docker_network.app_network.id
    }
  }

  mode {
    replicated {
      replicas = 1
    }
  }

  depends_on = [docker_network.app_network]
}

# Backend (httpd) — read-only fs, tmpfs mounts, resource limits, health check, pinned image
resource "docker_service" "backend" {
  name = "backend"

  task_spec {
    container_spec {
      image = var.backend_image

      # Read-only root filesystem — malware cannot write to container disk
      read_only = true

      healthcheck {
        test     = ["CMD-SHELL", "wget -qO- http://localhost/ || exit 1"]
        interval = "15s"
        timeout  = "5s"
        retries  = 3
      }

      # tmpfs for paths httpd must write to
      mounts {
        target = "/usr/local/apache2/logs"
        type   = "tmpfs"
      }

      mounts {
        target = "/tmp"
        type   = "tmpfs"
      }

      labels {
        label = "app"
        value = "backend"
      }
    }

    resources {
      limits {
        nano_cpus    = 500000000  # 0.5 CPU
        memory_bytes = 268435456  # 256 MB
      }
      reservation {
        nano_cpus    = 100000000  # 0.1 CPU
        memory_bytes = 67108864   # 64 MB
      }
    }

    networks_advanced {
      name = docker_network.app_network.id
    }

    placement {
      constraints = ["node.hostname == dnf-olms-app-01"]
    }
  }

  mode {
    replicated {
      replicas = 1
    }
  }

  depends_on = [docker_network.app_network]
}

# Nginx — resource limits, health check, pinned image, cap drop via post-apply script
# Note: read_only skipped for nginx — entrypoint modifies /etc/nginx/conf.d at startup
resource "docker_service" "nginx" {
  name = "nginx"

  task_spec {
    container_spec {
      image = var.nginx_image

      healthcheck {
        test         = ["CMD", "wget", "-qO-", "http://localhost/"]
        interval     = "15s"
        timeout      = "5s"
        retries      = 3
        start_period = "10s"
      }

      labels {
        label = "app"
        value = "nginx"
      }
    }

    resources {
      limits {
        nano_cpus    = 500000000  # 0.5 CPU
        memory_bytes = 268435456  # 256 MB
      }
      reservation {
        nano_cpus    = 100000000  # 0.1 CPU
        memory_bytes = 67108864   # 64 MB
      }
    }

    networks_advanced {
      name = docker_network.app_network.id
    }

    placement {
      constraints = ["node.hostname == dnf-olms-dba-01"]
    }
  }

  mode {
    replicated {
      replicas = 1
    }
  }

  endpoint_spec {
    ports {
      target_port    = 80
      published_port = 80
      protocol       = "tcp"
    }
  }

  depends_on = [docker_network.app_network]
}

# Consul — resource limits, health check, pinned image, HTTPS only
resource "docker_service" "consul" {
  name = "consul"

  task_spec {
    container_spec {
      image = var.consul_image
      command = [
        "docker-entrypoint.sh",
        "agent", "-server", "-bootstrap-expect=1", "-ui", "-client=0.0.0.0",
        "-advertise=10.245.0.11",
        "-config-file=/etc/consul/config/tls.json"
      ]

      healthcheck {
        test     = ["CMD", "wget", "--no-check-certificate", "-qO-", "https://localhost:8501/v1/status/leader"]
        interval = "15s"
        timeout  = "5s"
        retries  = 3
      }

      mounts {
        target    = "/etc/consul/certs"
        source    = "/etc/consul/certs"
        type      = "bind"
        read_only = true
      }

      mounts {
        target    = "/etc/consul/config"
        source    = "/etc/consul/config"
        type      = "bind"
        read_only = true
      }

      labels {
        label = "app"
        value = "consul"
      }
    }

    resources {
      limits {
        nano_cpus    = 500000000  # 0.5 CPU
        memory_bytes = 536870912  # 512 MB
      }
      reservation {
        nano_cpus    = 100000000  # 0.1 CPU
        memory_bytes = 134217728  # 128 MB
      }
    }

    networks_advanced {
      name = docker_network.app_network.id
    }

    placement {
      constraints = ["node.role == manager"]
    }
  }

  mode {
    replicated {
      replicas = 1
    }
  }

  endpoint_spec {
    ports {
      target_port    = 8501
      published_port = 8501
      protocol       = "tcp"
    }
    ports {
      target_port    = 8600
      published_port = 8600
      protocol       = "udp"
    }
  }

  depends_on = [docker_network.app_network]
}

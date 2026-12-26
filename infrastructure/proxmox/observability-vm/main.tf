data "proxmox_file" "ubuntu_cloud_image" {
  content_type = "import"
  datastore_id = var.image_datastore
  file_name    = var.image_file_name
  node_name    = var.image_node
}

locals {
  address_ip = split("/", var.address)[0]

  cloud_init = "#cloud-config\n${yamlencode({
    hostname            = "monitoring"
    manage_etc_hosts    = true
    ssh_authorized_keys = var.ssh_public_keys
    package_update      = true
    packages            = ["qemu-guest-agent", "ca-certificates", "curl", "gnupg", "ufw"]
    write_files = [
      {
        path        = "/etc/netplan/50-cloud-init.yaml"
        owner       = "root:root"
        permissions = "0600"
        content = templatefile("${path.module}/files/netplan.yaml.tftpl", {
          address = var.address
          gateway = var.gateway
        })
      },
      {
        path        = "/opt/observability/bootstrap.sh"
        owner       = "root:root"
        permissions = "0750"
        content = replace(
          templatefile("${path.module}/files/bootstrap.sh.tftpl", {
            management_cidr = var.management_cidr
            ceph_cidr       = var.ceph_cidr
            pod_cidr        = var.pod_cidr
          }),
          "\r\n",
          "\n",
        )
      },
      {
        path        = "/opt/observability/compose.yaml"
        owner       = "root:root"
        permissions = "0644"
        content = templatefile("${path.module}/files/compose.yaml.tftpl", {
          prometheus_retention = var.prometheus_retention
        })
      },
      {
        path        = "/opt/observability/prometheus.yml"
        owner       = "root:root"
        permissions = "0644"
        content     = file("${path.module}/files/prometheus.yml")
      },
      {
        path        = "/opt/observability/loki.yaml"
        owner       = "root:root"
        permissions = "0644"
        content = templatefile("${path.module}/files/loki.yaml.tftpl", {
          loki_retention = var.loki_retention
        })
      },
      {
        path        = "/opt/observability/grafana-datasources.yaml"
        owner       = "root:root"
        permissions = "0644"
        content     = file("${path.module}/files/grafana-datasources.yaml")
      },
      {
        path        = "/opt/observability/grafana-dashboard-provider.yaml"
        owner       = "root:root"
        permissions = "0644"
        content     = file("${path.module}/files/grafana-dashboard-provider.yaml")
      },
      {
        path        = "/opt/observability/dashboards/kubernetes-overview.json"
        owner       = "root:root"
        permissions = "0644"
        content     = file("${path.module}/files/dashboards/kubernetes-overview.json")
      },
      {
        path        = "/opt/observability/dashboards/kubernetes-workloads.json"
        owner       = "root:root"
        permissions = "0644"
        content     = file("${path.module}/files/dashboards/kubernetes-workloads.json")
      },
      {
        path        = "/opt/observability/dashboards/kubernetes-nodes.json"
        owner       = "root:root"
        permissions = "0644"
        content     = file("${path.module}/files/dashboards/kubernetes-nodes.json")
      },
      {
        path        = "/opt/observability/dashboards/kubernetes-all-jobs.json"
        owner       = "root:root"
        permissions = "0644"
        content     = file("${path.module}/files/dashboards/kubernetes-all-jobs.json")
      },
      {
        path        = "/etc/observability/grafana.env"
        owner       = "root:root"
        permissions = "0600"
        content = templatefile("${path.module}/files/grafana.env.tftpl", {
          address = local.address_ip
        })
      },
      {
        path        = "/etc/observability/loki-s3.env"
        owner       = "root:root"
        permissions = "0600"
        content     = ""
      },
      {
        path        = "/etc/docker/daemon.json"
        owner       = "root:root"
        permissions = "0644"
        content     = file("${path.module}/files/docker-daemon.json")
      }
    ]
    runcmd = [
      ["systemctl", "start", "qemu-guest-agent"],
      ["netplan", "apply"],
      ["bash", "/opt/observability/bootstrap.sh"]
    ]
  })}"
}

resource "proxmox_virtual_environment_file" "cloud_init" {
  content_type = "snippets"
  datastore_id = var.snippet_datastore
  node_name    = var.snippet_node

  source_raw {
    data      = local.cloud_init
    file_name = "monitoring-${var.vm_id}.yaml"
  }
}

resource "proxmox_virtual_environment_vm" "monitoring" {
  name        = "monitoring"
  description = "Grafana, Prometheus, and Loki; managed by OpenTofu"
  node_name   = var.node
  vm_id       = var.vm_id
  tags        = ["monitoring", "opentofu"]

  agent {
    enabled = true

    wait_for_ip {
      ipv4  = true
      cidrs = [var.management_cidr]
    }
  }

  cpu {
    cores = var.cores
    type  = "x86-64-v3"
  }

  memory {
    dedicated = var.memory_mib
  }

  disk {
    datastore_id = var.vm_datastore
    interface    = "virtio0"
    import_from  = data.proxmox_file.ubuntu_cloud_image.id
    size         = var.disk_gb
  }

  network_device {
    bridge = var.bridge
  }

  initialization {
    datastore_id      = var.vm_datastore
    user_data_file_id = proxmox_virtual_environment_file.cloud_init.id

    ip_config {
      ipv4 {
        address = var.address
        gateway = var.gateway
      }
    }

    user_account {
      username = "ubuntu"
      keys     = var.ssh_public_keys
    }
  }

  operating_system {
    type = "l26"
  }

  lifecycle {
    # Cloud-init is only applied at first boot; a new snippet must not replace the VM.
    ignore_changes = [
      initialization[0].user_data_file_id,
      initialization[0].user_account[0].keys,
    ]

    precondition {
      condition     = cidrsubnet(var.address, 0, 0) == cidrsubnet(var.management_cidr, 0, 0)
      error_message = "The monitoring VM address must belong to the configured management subnet."
    }
  }
}

output "vm_id" {
  value = proxmox_virtual_environment_vm.monitoring.vm_id
}

output "address" {
  value = var.address
}

output "grafana_url" {
  value = "http://${local.address_ip}:3000"
}

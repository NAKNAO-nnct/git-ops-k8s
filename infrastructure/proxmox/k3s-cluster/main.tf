resource "random_password" "k3s_token" {
  length  = 48
  special = false
}

locals {
  ssh_authorized_keys = distinct(concat(
    [trimspace(var.ssh_public_key)],
    [for key in var.additional_ssh_public_keys : trimspace(key)]
  ))

  ssh_authorized_keys_script = <<-SCRIPT
    set -euo pipefail

    user=ubuntu
    home="$(getent passwd "$user" | cut -d: -f6)"
    if [[ -z "$home" ]]; then
      echo "Could not find the ubuntu home directory." >&2
      exit 1
    fi

    authorized_keys="$home/.ssh/authorized_keys"
    install -d -o "$user" -g "$user" -m 700 "$home/.ssh"
    touch "$authorized_keys"
    chown "$user:$user" "$authorized_keys"
    chmod 600 "$authorized_keys"

    key_file="$(mktemp)"
    tmp_file=""
    cleanup() {
      rm -f "$key_file"
      if [[ -n "$tmp_file" ]]; then
        rm -f "$tmp_file"
      fi
    }
    trap cleanup EXIT

    cat > "$key_file" <<'GITHUB_KEYS'
    ${join("\n", local.ssh_authorized_keys)}
    GITHUB_KEYS

    while IFS=' ' read -r key_type key_blob _; do
      [[ -n "$key_type" ]] || continue
      if [[ -z "$key_blob" ]]; then
        echo "Found an invalid SSH public key." >&2
        exit 1
      fi
      if ! awk -v type="$key_type" -v blob="$key_blob" '$1 == type && $2 == blob { found = 1 } END { exit !found }' "$authorized_keys"; then
        printf '%s %s\n' "$key_type" "$key_blob" >> "$authorized_keys"
      fi
    done < "$key_file"

    tmp_file="$(mktemp)"
    awk 'NR == FNR { target[$1 " " $2] = 1; next } { id = $1 " " $2; if (id in target && seen[id]++) next; print }' "$key_file" "$authorized_keys" > "$tmp_file"
    cat "$tmp_file" > "$authorized_keys"
    chown "$user:$user" "$authorized_keys"
    chmod 600 "$authorized_keys"

    while IFS=' ' read -r key_type key_blob _; do
      [[ -n "$key_type" ]] || continue
      count="$(awk -v type="$key_type" -v blob="$key_blob" '$1 == type && $2 == blob { n++ } END { print n + 0 }' "$authorized_keys")"
      if [[ "$count" -ne 1 ]]; then
        echo "An SSH public key was not present exactly once." >&2
        exit 1
      fi
    done < "$key_file"

    echo "SSH public keys synchronized."
  SCRIPT

  ssh_authorized_keys_payload = base64encode(replace(local.ssh_authorized_keys_script, "\r", ""))

  nodes = {
    "k3s-master-pve01" = {
      node      = "pve01"
      vm_id     = 9300
      role      = "server"
      bootstrap = true
      cores     = 2
      memory    = 4096
      disk_gb   = 40
    }
    "k3s-worker-pve01" = {
      node      = "pve01"
      vm_id     = 9301
      role      = "agent"
      bootstrap = false
      cores     = 24
      memory    = 32768
      disk_gb   = 64
    }
    "k3s-master-pve03" = {
      node      = "pve03"
      vm_id     = 9302
      role      = "server"
      bootstrap = false
      cores     = 2
      memory    = 4096
      disk_gb   = 40
    }
    "k3s-worker-pve03" = {
      node      = "pve03"
      vm_id     = 9303
      role      = "agent"
      bootstrap = false
      cores     = 24
      memory    = 32768
      disk_gb   = 64
    }
    "k3s-master-pve04" = {
      node      = "pve04"
      vm_id     = 9304
      role      = "server"
      bootstrap = false
      cores     = 2
      memory    = 4096
      disk_gb   = 40
    }
    "k3s-worker-pve04" = {
      node      = "pve04"
      vm_id     = 9305
      role      = "agent"
      bootstrap = false
      cores     = 24
      memory    = 32768
      disk_gb   = 64
    }
  }

  dockerhub_cache_endpoints = [
    for name, node in local.nodes :
    "http://${split("/", var.node_addresses[name].ceph)[0]}:32000"
    if node.role == "agent"
  ]

  k3s_registries_config = yamlencode({
    mirrors = {
      "docker.io" = {
        endpoint = local.dockerhub_cache_endpoints
      }
    }
  })

  k3s_config = {
    for name, node in local.nodes : name => yamlencode(merge(
      {
        token       = random_password.k3s_token.result
        "node-ip"   = split("/", var.node_addresses[name].ceph)[0]
        "node-name" = name
        "kubelet-arg" = concat(node.role == "server" ? ["pod-manifest-path=/var/lib/rancher/k3s/agent/pod-manifests"] : [], [
          "image-credential-provider-bin-dir=/usr/local/bin",
          "image-credential-provider-config=/etc/rancher/k3s/credential-provider-config.yaml"
        ])
      },
      node.role == "server" ? {
        "tls-san"    = [var.api_vip]
        "node-taint" = ["node-role.kubernetes.io/control-plane=true:NoSchedule"]
        disable      = ["traefik", "servicelb"]
        "kube-apiserver-arg" = [
          "service-account-issuer=${var.service_account_issuer}",
          "service-account-issuer=https://kubernetes.default.svc.cluster.local",
          "service-account-jwks-uri=${var.service_account_issuer}/openid/v1/jwks",
          "authentication-config=/etc/rancher/k3s/authentication-config.yaml"
        ]
      } : {},
      node.role == "server" ? {
        "flannel-backend" = "none"
      } : {},
      node.role == "server" ? {
        "disable-network-policy" = true
      } : {},
      node.bootstrap ? {
        "cluster-init" = true
        } : {
        server = "https://${var.api_vip}:6443"
      },
      node.role == "agent" ? {
        "node-label" = ["k3s-role=worker"]
      } : {}
    ))
  }

  kube_vip_image = "ghcr.io/kube-vip/kube-vip:${var.kube_vip_version}"

  bootstrap_scripts = {
    for name, node in local.nodes : name => <<-SCRIPT
      #!/usr/bin/env bash
      set -euo pipefail

      curl -fsSL https://awscli.amazonaws.com/v2/install.sh -o /tmp/aws-cli-install.sh
      curl -fsSL https://awscli.amazonaws.com/v2/install.sh.sig -o /tmp/aws-cli-install.sh.sig
      gpg --batch --import /etc/rancher/k3s/aws-cli-public-key.asc >/dev/null 2>&1
      aws_cli_key_fingerprint="$(gpg --batch --with-colons --fingerprint A6310ACC4672475C | awk -F: '$1 == "fpr" { print $10; exit }')"
      if [ "$aws_cli_key_fingerprint" != "FB5DB77FD5C118B80511ADA8A6310ACC4672475C" ]; then
        echo "AWS CLI installer signing key fingerprint did not match." >&2
        exit 1
      fi
      gpg --batch --verify /tmp/aws-cli-install.sh.sig /tmp/aws-cli-install.sh
      bash /tmp/aws-cli-install.sh --system
      rm -f /tmp/aws-cli-install.sh /tmp/aws-cli-install.sh.sig
      if ! AWS_PAGER="" aws signin create-bearer-token help >/dev/null 2>&1; then
        echo "The installed AWS CLI does not support Sign-In bearer tokens." >&2
        exit 1
      fi

      wait_for_api() {
        local url="$1"
        local attempt
        for attempt in $(seq 1 360); do
          if curl --insecure --silent --fail --connect-timeout 2 "$url" >/dev/null 2>&1; then
            return 0
          fi
          sleep 5
        done
        printf 'Timed out waiting for Kubernetes API: %s\n' "$url" >&2
        return 1
      }

      curl -fsSL https://get.k3s.io -o /tmp/install-k3s.sh
%{if node.bootstrap~}
      INSTALL_K3S_VERSION='${var.k3s_version}' sh /tmp/install-k3s.sh server
      wait_for_api "https://127.0.0.1:6443/ping"
%{else~}
      wait_for_api "https://${var.api_vip}:6443/ping"
      INSTALL_K3S_VERSION='${var.k3s_version}' sh /tmp/install-k3s.sh ${node.role}
%{if node.role == "server"~}
      wait_for_api "https://127.0.0.1:6443/ping"
%{endif~}
%{endif~}
%{if node.role == "server"~}
      internal_iface="$(ip -o -4 addr show | awk -v ip='${split("/", var.node_addresses[name].ceph)[0]}' '$4 ~ ("^" ip "/") { print $2; exit }')"
      if [ -z "$internal_iface" ]; then
        echo "Could not identify the internal interface for ${name}" >&2
        exit 1
      fi

      kube_vip_image='${local.kube_vip_image}'
      /usr/local/bin/k3s ctr images pull "$kube_vip_image"
      /usr/local/bin/k3s ctr run --rm --net-host "$kube_vip_image" kube-vip \
        /kube-vip manifest pod \
        --interface "$internal_iface" \
        --address '${var.api_vip}' \
        --k8sConfigPath /etc/rancher/k3s/k3s.yaml \
        --controlplane \
        --arp \
        --leaderElection > /tmp/kube-vip.yaml
      sed -i '/^    - manager$/a\    - --k8sConfigPath=/etc/rancher/k3s/k3s.yaml' /tmp/kube-vip.yaml
      install -d -m 0755 /var/lib/rancher/k3s/agent/pod-manifests
      install -m 0644 /tmp/kube-vip.yaml /var/lib/rancher/k3s/agent/pod-manifests/kube-vip.yaml
      wait_for_api "https://${var.api_vip}:6443/ping"
%{endif~}
    SCRIPT
  }

  cloud_init = {
    for name, node in local.nodes : name => "#cloud-config\n${yamlencode({
      hostname            = name
      manage_etc_hosts    = true
      package_update      = true
      ssh_authorized_keys = [trimspace(var.ssh_public_key)]
      packages            = ["qemu-guest-agent", "curl", "ca-certificates", "gnupg", "unzip", "python3"]
      write_files = [
        {
          path        = "/etc/rancher/k3s/config.yaml"
          owner       = "root:root"
          permissions = "0600"
          content     = local.k3s_config[name]
        },
        {
          path        = "/etc/rancher/k3s/authentication-config.yaml"
          owner       = "root:root"
          permissions = "0600"
          content     = file("${path.module}/files/oidc-authentication-config.yaml")
        },
        {
          path        = "/etc/rancher/k3s/registries.yaml"
          owner       = "root:root"
          permissions = "0600"
          content     = local.k3s_registries_config
        },
        {
          path        = "/etc/rancher/k3s/credential-provider-config.yaml"
          owner       = "root:root"
          permissions = "0644"
          content     = file("${path.module}/files/ecr-credential-provider.yaml")
        },
        {
          path        = "/usr/local/bin/ecr-credential-provider"
          owner       = "root:root"
          permissions = "0755"
          content     = file("${path.module}/files/ecr_credential_provider.py")
        },
        {
          path        = "/etc/rancher/k3s/aws-cli-public-key.asc"
          owner       = "root:root"
          permissions = "0644"
          content     = file("${path.module}/files/aws-cli-public-key.asc")
        }
      ]
      runcmd = [
        ["systemctl", "enable", "--now", "qemu-guest-agent"],
        ["bash", "-lc", replace(local.bootstrap_scripts[name], "\r", "")]
      ]
    })}"
  }
}

resource "proxmox_download_file" "ubuntu_cloud_image" {
  content_type       = "import"
  datastore_id       = var.image_datastore
  file_name          = "ubuntu-26.04-server-cloudimg-amd64.qcow2"
  node_name          = var.image_node
  url                = var.ubuntu_cloud_image_url
  checksum           = var.ubuntu_cloud_image_sha256
  checksum_algorithm = "sha256"
}

resource "proxmox_virtual_environment_file" "cloud_init" {
  for_each     = local.nodes
  content_type = "snippets"
  datastore_id = var.snippet_datastore
  node_name    = var.snippet_node

  source_raw {
    data      = local.cloud_init[each.key]
    file_name = "${each.key}-${each.value.vm_id}.yaml"
  }
}

resource "proxmox_virtual_environment_vm" "k3s" {
  for_each        = local.nodes
  name            = each.key
  description     = "K3s HA ${each.value.role} node; managed by OpenTofu"
  node_name       = each.value.node
  vm_id           = each.value.vm_id
  tags            = ["k3s-ha", "opentofu", each.value.role]
  stop_on_destroy = true

  agent {
    enabled = true

    wait_for_ip {
      ipv4  = true
      cidrs = [var.primary_cidr]
    }
  }

  cpu {
    cores = each.value.cores
    type  = "x86-64-v3"
  }

  memory {
    dedicated = each.value.memory
  }

  disk {
    datastore_id = var.vm_datastore
    interface    = "virtio0"
    import_from  = proxmox_download_file.ubuntu_cloud_image.id
    size         = each.value.disk_gb
  }

  network_device {
    bridge = var.primary_bridge
  }

  network_device {
    bridge = var.ceph_bridge
  }

  initialization {
    datastore_id      = var.vm_datastore
    user_data_file_id = proxmox_virtual_environment_file.cloud_init[each.key].id

    ip_config {
      ipv4 {
        address = var.node_addresses[each.key].primary
        gateway = var.primary_gateway
      }
    }

    ip_config {
      ipv4 {
        address = var.node_addresses[each.key].ceph
      }
    }

    user_account {
      username = "ubuntu"
      keys     = [trimspace(var.ssh_public_key)]
    }
  }

  operating_system {
    type = "l26"
  }

  lifecycle {
    precondition {
      condition = (
        alltrue([
          for address in values(var.node_addresses) :
          cidrnetmask(address.primary) == cidrnetmask(var.primary_cidr) &&
          cidrsubnet(address.primary, 0, 0) == cidrsubnet(var.primary_cidr, 0, 0) &&
          cidrnetmask(address.ceph) == cidrnetmask(var.ceph_cidr) &&
          cidrsubnet(address.ceph, 0, 0) == cidrsubnet(var.ceph_cidr, 0, 0)
        ]) &&
        cidrsubnet(var.primary_cidr, 0, 0) != cidrsubnet(var.ceph_cidr, 0, 0) &&
        cidrnetmask("${var.api_vip}/${split("/", var.ceph_cidr)[1]}") == cidrnetmask(var.ceph_cidr) &&
        cidrsubnet("${var.api_vip}/${split("/", var.ceph_cidr)[1]}", 0, 0) == cidrsubnet(var.ceph_cidr, 0, 0) &&
        cidrnetmask("${var.primary_gateway}/${split("/", var.primary_cidr)[1]}") == cidrnetmask(var.primary_cidr) &&
        cidrsubnet("${var.primary_gateway}/${split("/", var.primary_cidr)[1]}", 0, 0) == cidrsubnet(var.primary_cidr, 0, 0) &&
        !contains([for address in values(var.node_addresses) : split("/", address.ceph)[0]], var.api_vip) &&
        !contains([for address in values(var.node_addresses) : split("/", address.primary)[0]], var.primary_gateway) &&
        var.api_vip != var.primary_gateway
      )
      error_message = "Primary and internal networks must differ; node IPs and the API VIP must be unique addresses in their configured subnets."
    }
  }
}

output "kubernetes_api_endpoint" {
  description = "K3s API endpoint advertised by kube-vip."
  value       = "https://${var.api_vip}:6443"
}

output "node_addresses" {
  description = "Static primary and Ceph addresses assigned to each K3s node."
  value       = var.node_addresses
}

output "vm_ids" {
  description = "Proxmox VM IDs for the six K3s nodes."
  value       = { for name, vm in proxmox_virtual_environment_vm.k3s : name => vm.vm_id }
}

resource "terraform_data" "ssh_authorized_keys" {
  for_each = local.nodes

  triggers_replace = {
    keys_hash = sha256(local.ssh_authorized_keys_payload)
  }

  lifecycle {
    replace_triggered_by = [proxmox_virtual_environment_vm.k3s[each.key]]
  }

  provisioner "remote-exec" {
    inline = [
      "qm guest exec ${each.value.vm_id} --synchronous 1 --timeout 120 -- /bin/bash -lc 'printf %s ${local.ssh_authorized_keys_payload} | base64 -d | /bin/bash' | python3 -c 'import json,sys; result=json.load(sys.stdin); sys.stdout.write(result.get(\"out-data\", \"\")); sys.stderr.write(result.get(\"err-data\", \"\")); sys.exit(result.get(\"exitcode\", 1))'"
    ]

    connection {
      type        = "ssh"
      host        = "${each.value.node}${local.proxmox_ssh_domain}"
      user        = var.ssh_username
      private_key = file(pathexpand(var.ssh_private_key_path))
    }
  }
}

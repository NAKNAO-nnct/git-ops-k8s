variable "proxmox_endpoint" {
  type        = string
  description = "Trusted HTTPS URL for the Proxmox API."
}

variable "ssh_username" {
  type        = string
  description = "Proxmox SSH account allowed to upload Cloud-init snippets."
  default     = "root"
}

variable "ssh_private_key_path" {
  type        = string
  description = "Path to the private SSH key used to upload Cloud-init snippets."
  default     = "~/.ssh/id_ed25519"
}

variable "ssh_public_keys" {
  type        = list(string)
  description = "Public SSH keys installed for the ubuntu user."
}

variable "node" {
  type        = string
  description = "Proxmox node that will run the monitoring VM."
}

variable "vm_id" {
  type        = number
  description = "Unique Proxmox VM ID."
}

variable "bridge" {
  type        = string
  description = "Proxmox bridge for the management-network NIC."
  default     = "vmbr1"
}

variable "address" {
  type        = string
  description = "Static IPv4 address in CIDR notation."

  validation {
    condition     = can(cidrnetmask(var.address))
    error_message = "address must be a valid IPv4 CIDR."
  }
}

variable "gateway" {
  type        = string
  description = "Default gateway for the VM."
}

variable "management_cidr" {
  type        = string
  description = "Management subnet allowed to access Grafana and SSH."
  default     = "172.26.27.0/24"
}

variable "ceph_cidr" {
  type        = string
  description = "Internal cluster subnet allowed to send metrics and logs."
  default     = "172.26.26.0/24"
}

variable "pod_cidr" {
  type        = string
  description = "Kubernetes pod subnet allowed to send metrics and logs."
  default     = "10.42.0.0/16"
}

variable "cores" {
  type        = number
  description = "vCPU count for the monitoring VM."
  default     = 4
}

variable "memory_mib" {
  type        = number
  description = "Memory in MiB for the monitoring VM."
  default     = 8192
}

variable "disk_gb" {
  type        = number
  description = "Ceph-backed boot disk size in GiB."
  default     = 200
}

variable "vm_datastore" {
  type        = string
  description = "Shared RBD datastore for the VM boot disk."
  default     = "ceph-pool"
}

variable "image_node" {
  type        = string
  description = "Node on which the shared Ubuntu Cloud Image is registered."
  default     = "pve01"
}

variable "image_datastore" {
  type        = string
  description = "Shared datastore containing the Ubuntu Cloud Image."
  default     = "cephfs"
}

variable "image_file_name" {
  type        = string
  description = "Existing Ubuntu Cloud Image created by the K3s Terraform root."
  default     = "ubuntu-26.04-server-cloudimg-amd64.qcow2"
}

variable "snippet_node" {
  type        = string
  description = "Proxmox node used to upload the Cloud-init snippet."
  default     = "pve01"
}

variable "snippet_datastore" {
  type        = string
  description = "Shared datastore with the snippets content type enabled."
  default     = "cephfs"
}

variable "prometheus_retention" {
  type        = string
  description = "Prometheus time-series retention."
  default     = "30d"
}

variable "loki_retention" {
  type        = string
  description = "Loki log retention."
  default     = "336h"
}

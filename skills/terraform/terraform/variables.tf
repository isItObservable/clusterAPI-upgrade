# --- Proxmox API connection (supply via TF_VAR_* env or terraform.tfvars) ---

variable "pm_api_url" {
  description = "Proxmox API base URL, e.g. https://your-proxmox-host:8006/api2/json"
  type        = string
}

variable "pm_api_token_id" {
  description = "Proxmox API token id, e.g. user@realm!tokenname"
  type        = string
}

variable "pm_api_token_secret" {
  description = "Proxmox API token secret (UUID). Set via TF_VAR_pm_api_token_secret; never commit."
  type        = string
  sensitive   = true
}

variable "pm_tls_insecure" {
  description = "Skip TLS verification (self-signed Proxmox cert). Prefer a trusted CA."
  type        = bool
  default     = false
}

# --- VM provisioning ---

variable "target_node" {
  description = "Proxmox node to create the VM(s) on."
  type        = string
}

variable "template_name" {
  description = "Name of the source VM template to clone (e.g. the CAPMOX golden image)."
  type        = string
}

variable "name_prefix" {
  description = "Name prefix for created VMs; index is appended."
  type        = string
  default     = "tf-node"
}

variable "vm_count" {
  description = "How many VMs to clone from the template."
  type        = number
  default     = 1
}

variable "cores" {
  description = "vCPU cores per VM."
  type        = number
  default     = 2
}

variable "memory" {
  description = "Memory (MiB) per VM."
  type        = number
  default     = 4096
}

variable "disk_size" {
  description = "Boot disk size for each VM (e.g. \"40G\")."
  type        = string
  default     = "40G"
}

variable "storage" {
  description = "Proxmox storage pool for the boot disk (e.g. local-lvm)."
  type        = string
  default     = "local-lvm"
}

variable "network_bridge" {
  description = "Proxmox bridge to attach the VM NIC to."
  type        = string
  default     = "vmbr0"
}

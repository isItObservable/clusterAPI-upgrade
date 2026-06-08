output "vm_names" {
  description = "Names of the created VMs."
  value       = [for vm in proxmox_vm_qemu.node : vm.name]
}

output "vm_ids" {
  description = "Proxmox VM IDs of the created VMs."
  value       = [for vm in proxmox_vm_qemu.node : vm.vmid]
}

output "default_ipv4" {
  description = "Default IPv4 reported by the guest agent (may be empty until the agent reports)."
  value       = [for vm in proxmox_vm_qemu.node : vm.default_ipv4_address]
}

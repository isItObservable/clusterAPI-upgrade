# Clone N VMs from an existing Proxmox template (e.g. the CAPMOX golden image
# built by the proxmox-k8s-template skill). This is the imperative IaC path for
# standalone VMs (a bastion, a Harbor host, a Kind bootstrap box). For workload
# *cluster* nodes prefer Cluster API / CAPMOX — see the README's "When NOT to
# use" note.
resource "proxmox_vm_qemu" "node" {
  count       = var.vm_count
  name        = "${var.name_prefix}-${count.index}"
  target_node = var.target_node
  clone       = var.template_name
  full_clone  = true

  agent   = 1
  cores   = var.cores
  sockets = 1
  memory  = var.memory
  scsihw  = "virtio-scsi-single"
  onboot  = true

  disk {
    slot    = "scsi0"
    type    = "disk"
    storage = var.storage
    size    = var.disk_size
  }

  network {
    id     = 0
    model  = "virtio"
    bridge = var.network_bridge
  }

  lifecycle {
    ignore_changes = [network]
  }
}

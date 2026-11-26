terraform {
  required_version = ">= 1.4"
}
variable "vms" {
  type = map(object({
    cpu = number
    ram_mb = number
    disk_gb = number
  }))
  validation {
    condition = alltrue([for name, vm in var.vms : can(regex("^[a-z][a-z0-9-]{0,62}$", name)) && vm.cpu >= 1 && vm.ram_mb >= 1024 && vm.disk_gb >= 10])
    error_message = "Use lowercase DNS-style names, at least 1 CPU, 1024 MB RAM and 10 GB disk."
  }
}
variable "switch_name" { type = string }
variable "vm_root" { type = string }
variable "base_vhdx" { type = string }
variable "oscdimg" { type = string }
variable "ssh_public_key" { type = string }
variable "username" {
  type = string
  default = "ubuntu"
  validation {
    condition = can(regex("^[a-z_][a-z0-9_-]*$", var.username))
    error_message = "Use a valid Linux username."
  }
}
resource "terraform_data" "vm" {
  for_each = var.vms
  input = {
    name = each.key
    root = var.vm_root
    script = abspath("${path.module}/vm.ps1")
  }
  triggers_replace = {
    spec = each.value
    root = var.vm_root
    switch_name = var.switch_name
    base_vhdx = var.base_vhdx
    username = var.username
    ssh_public_key = var.ssh_public_key
  }
  provisioner "local-exec" {
    interpreter = ["PowerShell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command"]
    command = "& $env:VM_SCRIPT -Action Create"
    environment = {
      VM_SCRIPT = self.input.script
      VM_NAME = each.key
      VM_ROOT = var.vm_root
      VM_BASE = var.base_vhdx
      VM_SWITCH = var.switch_name
      VM_CPU = tostring(each.value.cpu)
      VM_RAM = tostring(each.value.ram_mb)
      VM_DISK = tostring(each.value.disk_gb)
      VM_USER = var.username
      VM_KEY = var.ssh_public_key
      VM_OSCDIMG = var.oscdimg
    }
  }
  provisioner "local-exec" {
    when = destroy
    interpreter = ["PowerShell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command"]
    command = "& $env:VM_SCRIPT -Action Destroy"
    environment = {
      VM_SCRIPT = self.input.script
      VM_NAME = self.input.name
      VM_ROOT = self.input.root
    }
  }
}
output "vm_names" { value = keys(var.vms) }

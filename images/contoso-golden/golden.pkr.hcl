// golden.pkr.hcl — the Windows golden image for load-bearing-vulnerable-bundle.
//
// One template, three AMIs, selected by -var bundle_mode=…:
//   full      baseline: vendor bundle installed, flagged DLL and all
//   deleted   the confident delete: whole bundle removed as "remediation"
//   surgical  the correct fix: only diag\legacy-logging removed
//
// Bake all three ahead of a shoot (Windows bakes run 30–60 min each) and
// persist them between shoots; on camera the roll is an SSM-pointer flip
// plus an instance refresh, never a live bake.

packer {
  required_plugins {
    amazon = {
      source  = "github.com/hashicorp/amazon"
      version = ">= 1.3.0"
    }
  }
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "bundle_mode" {
  type = string
  validation {
    condition     = contains(["full", "deleted", "surgical"], var.bundle_mode)
    error_message = "The bundle_mode must be full, deleted, or surgical."
  }
}

variable "instance_type" {
  type    = string
  default = "t3.large" // bake-time only; the scenario runs its own type
}

locals {
  timestamp = regex_replace(timestamp(), "[- TZ:]", "")
}

source "amazon-ebs" "windows" {
  region        = var.region
  instance_type = var.instance_type

  source_ami_filter {
    filters = {
      name                = "Windows_Server-2022-English-Full-Base-*"
      root-device-type    = "ebs"
      virtualization-type = "hvm"
    }
    owners      = ["amazon"]
    most_recent = true
  }

  communicator   = "winrm"
  winrm_username = "Administrator"
  winrm_use_ssl  = false
  winrm_insecure = true
  user_data_file = "${path.root}/scripts/winrm-userdata.ps1"

  // The sysprep provisioner shuts the instance down itself; Packer must not
  // race it with its own StopInstances call.
  disable_stop_instance = true

  ami_name        = "burndown-golden-${var.bundle_mode}-${local.timestamp}"
  ami_description = "burndown demo golden image (bundle_mode=${var.bundle_mode})"

  tags = {
    project     = "burndown"
    scenario    = "load-bearing-vulnerable-bundle"
    bundle_mode = var.bundle_mode
    ephemeral   = "false" // AMIs persist between shoots per demo-env conventions
  }
}

build {
  sources = ["source.amazon-ebs.windows"]

  // No trailing slash on source → Packer creates <basename> INSIDE destination,
  // so upload to C:\Windows\Temp (exists) yielding \vendor-bundle and \scripts.
  provisioner "file" {
    source      = "${path.root}/files/vendor-bundle"
    destination = "C:\\Windows\\Temp"
  }

  provisioner "file" {
    source      = "${path.root}/scripts"
    destination = "C:\\Windows\\Temp"
  }

  // AWS CLI v2: Get-ContosoTlsCertificate shells out to it at boot.
  provisioner "powershell" {
    inline = [
      "Write-Host 'installing AWS CLI v2'",
      "Invoke-WebRequest -Uri https://awscli.amazonaws.com/AWSCLIV2.msi -OutFile C:\\Windows\\Temp\\AWSCLIV2.msi",
      "Start-Process msiexec.exe -ArgumentList '/i','C:\\Windows\\Temp\\AWSCLIV2.msi','/qn' -Wait",
      "& 'C:\\Program Files\\Amazon\\AWSCLIV2\\aws.exe' --version",
    ]
  }

  provisioner "powershell" {
    inline = [
      "& C:\\Windows\\Temp\\scripts\\install-vendor-bundle.ps1 -Mode ${var.bundle_mode} -Source C:\\Windows\\Temp\\vendor-bundle -ScriptSource C:\\Windows\\Temp\\scripts",
    ]
  }

  provisioner "powershell" {
    inline = [
      "Remove-Item -Recurse -Force C:\\Windows\\Temp\\vendor-bundle, C:\\Windows\\Temp\\scripts",
    ]
  }

  // Documented EC2Launch v2 image-prep command; sysprep owns the shutdown
  // (disable_stop_instance on the source), Packer waits for stopped.
  // Attached on purpose — a detached child dies with the WinRM shell and
  // sysprep never runs. If the shutdown severs the connection first the
  // step exits 1; that's expected, and the stop-waiter is the real check.
  provisioner "powershell" {
    inline = [
      "& \"$env:ProgramFiles\\Amazon\\EC2Launch\\ec2launch.exe\" sysprep --shutdown=true",
    ]
    valid_exit_codes = [0, 1]
  }
}

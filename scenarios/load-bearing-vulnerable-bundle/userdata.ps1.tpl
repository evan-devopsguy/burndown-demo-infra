<powershell>
# Instance-launch user_data: undo two things the image bake leaves broken,
# then hand off to the boot chain baked into the image.

# EC2Launch v2 sysprep disables the SSM agent at bake time and nothing
# re-enables it on first boot — without this, no Session Manager.
Set-Service AmazonSSMAgent -StartupType Automatic
Start-Service AmazonSSMAgent

# The bake opens no inbound firewall rule; without this the ALB health
# check times out against a perfectly healthy listener.
New-NetFirewallRule -DisplayName 'Contoso service HTTP' -Direction Inbound `
  -Protocol TCP -LocalPort 80 -Action Allow | Out-Null

# The dependency this scenario is about lives one hop down — bootstrap.ps1
# imports Contoso.CertTools from the vendor bundle.
$env:Path = "$env:Path;C:\Program Files\Amazon\AWSCLIV2"
& 'C:\ProgramData\Contoso\bootstrap.ps1' -SecretId '${secret_id}' *>> 'C:\ProgramData\Contoso\userdata.out'
</powershell>

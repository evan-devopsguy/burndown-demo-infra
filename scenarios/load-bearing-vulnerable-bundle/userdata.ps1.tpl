<powershell>
# Instance-launch user_data: hand off to the boot chain baked into the image.
# The dependency this scenario is about lives one hop down — bootstrap.ps1
# imports Contoso.CertTools from the vendor bundle.
$env:Path = "$env:Path;C:\Program Files\Amazon\AWSCLIV2"
& 'C:\ProgramData\Contoso\bootstrap.ps1' -SecretId '${secret_id}' *>> 'C:\ProgramData\Contoso\userdata.out'
</powershell>

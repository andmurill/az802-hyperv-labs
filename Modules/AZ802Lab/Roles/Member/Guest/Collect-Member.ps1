# Runs INSIDE a domain member over PowerShell Direct (member diagnostics (secure channel)).
# Called by the module with Invoke-LabGuest -ScriptFile. To run it by hand from the host:
#   Invoke-Command -VMName <VM> -Credential (Get-Credential) -FilePath <this file> -ArgumentList 'adlab.local'
# Arguments: $Domain (DNS name)

param($Domain)
$out = New-Object System.Collections.Generic.List[string]
$section = {
    param($title, $sb)
    $out.Add(''); $out.Add("===== $title")
    try { $out.Add(((& $sb) | Out-String -Width 250).TrimEnd()) } catch { $out.Add("(error: $($_.Exception.Message))") }
}
if ($Domain) { & $section "nltest /sc_verify:$Domain" { nltest "/sc_verify:$Domain" 2>&1 } }
$out -join "`r`n"

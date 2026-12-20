<#
.SYNOPSIS
Remove o Microsoft Edge e restos do Edge no Windows.

.DESCRIPTION
- Fecha os processos do Edge.
- Usa o desinstalador oficial do Edge, quando existir.
- Remove o pacote Appx do Edge.
- Remove as pastas do Edge se o desinstalador nao remover.
- Remove atalhos, tarefas agendadas, desabilita os servicos do Edge,
  remove chaves de registro e corrige as associacoes .htm/.html.
- Por padrao MANtem o WebView2 Runtime, que e necessario para varios apps.
  Use -RemoveWebView2 para remover tambem ele (quebra apps que o usam).
- Por padrao NAO apaga o perfil do Edge. Use -PurgeProfile para apagar
  historico, senhas e bookmarks (perda permanente).

.EXAMPLE
Simular sem alterar nada:
powershell -ExecutionPolicy Bypass -File .\Remover-Edge.ps1

.EXAMPLE
Remover de verdade (sem apagar o perfil):
powershell -ExecutionPolicy Bypass -File .\Remover-Edge.ps1 -Execute

.EXAMPLE
Remover e apagar o perfil local do Edge:
powershell -ExecutionPolicy Bypass -File .\Remover-Edge.ps1 -Execute -PurgeProfile
#>
[CmdletBinding()]
param(
    [switch]$Execute,
    [switch]$PurgeProfile,
    [switch]$RemoveWebView2
)

$ErrorActionPreference = 'Continue'
$Script:Problems = New-Object System.Collections.Generic.List[string]

if (-not $PSScriptRoot) {
    $PSScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
}

$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$Script:LogFile = Join-Path $PSScriptRoot ("Remover-Edge-log-{0}.txt" -f $Stamp)
$Script:BackupDir = Join-Path $PSScriptRoot ("Backup-Edge-{0}" -f $Stamp)

function Write-Log {
    param(
        [string]$Level = 'INFO',
        [string]$Message
    )
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    $color = 'Gray'
    switch ($Level) {
        'WARN'  { $color = 'Yellow' }
        'ERROR' { $color = 'Red' }
        'OK'    { $color = 'Green' }
    }
    Write-Host $line -ForegroundColor $color
    try {
        Add-Content -LiteralPath $Script:LogFile -Value $line -Encoding UTF8
    }
    catch {
        # Se nao conseguir gravar o log, o texto ainda aparece na tela.
    }
}

function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-EdgePackages {
    return @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -like 'Microsoft.MicrosoftEdge*' -and $_.Name -notlike '*DevTools*'
    })
}

function Get-EdgeVersions {
    $base = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge'
    if (-not (Test-Path $base)) {
        $alt = Join-Path $env:ProgramFiles 'Microsoft\Edge'
        if (Test-Path $alt) { $base = $alt }
    }
    $app = Join-Path $base 'Application'
    $versions = @()
    if (Test-Path $app) {
        $versions = @(Get-ChildItem -LiteralPath $app -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } |
            Sort-Object { [version]$_.Name } -Descending)
    }
    return @{ Base = $base; App = $app; Versions = $versions }
}

function Test-EdgeProgid {
    param([string]$Progid)
    if (-not $Progid) { return $false }
    return ($Progid -like 'MSEdge*' -or $Progid -like 'MicrosoftEdge*' -or $Progid -like 'Edge*')
}

function Get-UserChoiceProgid {
    $path = 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\http\UserChoice'
    if (Test-Path $path) {
        $p = Get-ItemProperty -LiteralPath $path -ErrorAction SilentlyContinue
        if ($p -and $p.Progid) { return $p.Progid }
    }
    return $null
}

function Get-AlternativeBrowser {
    $candidates = @(
        @{ Progid = 'BraveHTML';  Exe = 'C:\Program Files\BraveSoftware\Brave-Browser\Application\brave.exe' },
        @{ Progid = 'ChromeHTML'; Exe = 'C:\Program Files\Google\Chrome\Application\chrome.exe' },
        @{ Progid = 'FirefoxHTML'; Exe = 'C:\Program Files\Mozilla Firefox\firefox.exe' }
    )
    foreach ($c in $candidates) {
        if ((Test-Path $c.Exe) -and (Test-Path ("Registry::HKEY_CLASSES_ROOT\$($c.Progid)"))) {
            return $c.Progid
        }
    }
    return $null
}

function Backup-EdgeData {
    New-Item -ItemType Directory -Path $Script:BackupDir -Force | Out-Null
    $keys = @(
        'HKCU\Software\Microsoft\Edge',
        'HKLM\Software\Microsoft\Edge',
        'HKCU\Software\Microsoft\EdgeUpdate',
        'HKLM\Software\Microsoft\EdgeUpdate',
        'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    foreach ($k in $keys) {
        if (Test-Path ("Registry::$k")) {
            $safe = $k -replace '[\\/:]', '_'
            $out = Join-Path $Script:BackupDir ("{0}.reg" -f $safe)
            try {
                & reg export $k $out /y | Out-Null
                Write-Log -Level OK -Message ("Backup de registro: {0}" -f $k)
            }
            catch {
                Write-Log -Level WARN -Message ("Nao foi possivel backupar {0}" -f $k)
            }
        }
    }
    $tasks = Get-ScheduledTask | Where-Object { $_.TaskName -like '*Edge*' -or $_.TaskName -like '*MicrosoftEdge*' }
    foreach ($t in $tasks) {
        $out = Join-Path $Script:BackupDir (("{0}.xml" -f ($t.TaskName -replace '[\\/]', '_')))
        try {
            Export-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -FilePath $out -ErrorAction Stop
            Write-Log -Level OK -Message ("Backup de tarefa: {0}{1}" -f $t.TaskPath, $t.TaskName)
        }
        catch {
            Write-Log -Level WARN -Message ("Nao foi possivel backupar a tarefa {0}: {1}" -f $t.TaskName, $_.Exception.Message)
        }
    }
}

function Stop-EdgeProcesses {
    $procs = @(Get-Process -Name 'msedge', 'MicrosoftEdgeUpdate' -ErrorAction SilentlyContinue)
    if ($procs.Count -gt 0) {
        Write-Log -Message ("Fechando {0} processo(s) do Edge..." -f $procs.Count)
        $procs | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }
}

function Invoke-OfficialUninstall {
    $info = Get-EdgeVersions
    $setup = $null
    if ($info.Versions.Count -gt 0) {
        $candidate = Join-Path $info.Versions[0].FullName 'Installer\setup.exe'
        if (Test-Path $candidate) { $setup = $candidate }
    }
    if ($setup) {
        Write-Log -Message ("Rodando o desinstalador oficial: {0}" -f $setup)
        try {
            $p = Start-Process -FilePath $setup `
                -ArgumentList '--uninstall', '--system-level', '--force-uninstall' `
                -Wait -PassThru
            Write-Log -Message ("Desinstalador finalizou com codigo {0}." -f $p.ExitCode)
            if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) {
                Write-Log -Level WARN -Message "O desinstalador retornou codigo $($p.ExitCode); pode ser necessario revisar manualmente."
            }
        }
        catch {
            Write-Log -Level WARN -Message ("Falha ao rodar o desinstalador: {0}" -f $_.Exception.Message)
        }
    }
    else {
        Write-Log -Level WARN -Message "setup.exe oficial nao encontrado; tentando remover o pacote Appx."
    }
}

function Remove-EdgeAppxPackages {
    $pkgs = Get-EdgePackages
    if ($pkgs.Count -eq 0) {
        Write-Log -Message "Nenhum pacote Appx do Edge encontrado."
        return
    }
    foreach ($p in $pkgs) {
        Write-Log -Message ("Removendo pacote {0}" -f $p.PackageFullName)
        try {
            Remove-AppxPackage -Package $p.PackageFullName -AllUsers -ErrorAction Stop | Out-Null
            Write-Log -Level OK -Message ("Pacote removido (todos os usuarios): {0}" -f $p.Name)
        }
        catch {
            try {
                Remove-AppxPackage -Package $p.PackageFullName -ErrorAction Stop | Out-Null
                Write-Log -Level OK -Message ("Pacote removido (usuario atual): {0}" -f $p.Name)
            }
            catch {
                Write-Log -Level WARN -Message ("Falha ao remover o pacote {0}: {1}" -f $p.Name, $_.Exception.Message)
            }
        }
    }
}

function Remove-EdgeDirectories {
    $info = Get-EdgeVersions
    $paths = @()
    if ($info.Versions.Count -gt 0) { $paths += $info.Versions[0].FullName }
    if (Test-Path $info.Base) { $paths += $info.Base }
    $x86 = ${env:ProgramFiles(x86)}
    foreach ($extra in @(
        (Join-Path $x86 'Microsoft\EdgeCore'),
        (Join-Path $x86 'Microsoft\EdgeUpdate')
    )) {
        if (Test-Path $extra) { $paths += $extra }
    }
    foreach ($path in $paths) {
        Write-Log -Message ("Removendo pasta {0}" -f $path)
        try {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop
            Write-Log -Level OK -Message ("Pasta removida: {0}" -f $path)
        }
        catch {
            Write-Log -Level WARN -Message ("Nao foi possivel remover {0}: {1}" -f $path, $_.Exception.Message)
        }
    }
}

function Remove-EdgeScheduledTasks {
    $tasks = Get-ScheduledTask | Where-Object { $_.TaskName -like '*Edge*' -or $_.TaskName -like '*MicrosoftEdge*' }
    foreach ($t in $tasks) {
        Write-Log -Message ("Removendo tarefa {0}{1}" -f $t.TaskPath, $t.TaskName)
        try {
            Unregister-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -Confirm:$false -ErrorAction Stop
            Write-Log -Level OK -Message "Tarefa removida."
        }
        catch {
            Write-Log -Level WARN -Message ("Nao foi possivel remover a tarefa: {0}" -f $_.Exception.Message)
        }
    }
}

function Remove-EdgeServices {
    foreach ($name in @('edgeupdate', 'edgeupdatem', 'MicrosoftEdgeElevationService')) {
        $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
        if (-not $svc) { continue }
        try {
            if ($svc.Status -ne 'Stopped') {
                Stop-Service -Name $name -Force -ErrorAction SilentlyContinue
            }
            $output = & sc.exe delete $name 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Log -Level OK -Message ("Servico removido: {0}" -f $name)
            }
            else {
                Set-Service -Name $name -StartupType Disabled -ErrorAction SilentlyContinue
                Write-Log -Level WARN -Message ("Nao foi possivel remover o servico {0}; desabilitado. {1}" -f $name, ($output -join ' '))
            }
        }
        catch {
            try { Set-Service -Name $name -StartupType Disabled -ErrorAction SilentlyContinue } catch { }
            Write-Log -Level WARN -Message ("Nao foi possivel remover o servico {0}: {1}" -f $name, $_.Exception.Message)
        }
    }
}

function Remove-EdgeShortcuts {
    $roots = @(
        (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'),
        (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'),
        (Join-Path $env:USERPROFILE 'Desktop'),
        (Join-Path $env:PUBLIC 'Desktop')
    )
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        $links = Get-ChildItem -LiteralPath $root -Filter '*Edge*.lnk' -File -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like '*Microsoft Edge*' -and $_.Name -notlike '*WebView2*' }
        foreach ($l in $links) {
            Write-Log -Message ("Removendo atalho: {0}" -f $l.FullName)
            try {
                Remove-Item -LiteralPath $l.FullName -Force -ErrorAction Stop
                Write-Log -Level OK -Message "Atalho removido."
            }
            catch {
                Write-Log -Level WARN -Message ("Nao foi possivel remover o atalho: {0}" -f $_.Exception.Message)
            }
        }
    }
}

function Remove-EdgeRegistry {
    $keys = @(
        'HKCU:\Software\Microsoft\Edge',
        'HKLM:\Software\Microsoft\Edge',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe'
    )
    foreach ($k in $keys) {
        if (Test-Path $k) {
            Write-Log -Message ("Removendo chave de registro: {0}" -f $k)
            try {
                Remove-Item -LiteralPath $k -Recurse -Force -ErrorAction Stop
                Write-Log -Level OK -Message "Chave removida."
            }
            catch {
                Write-Log -Level WARN -Message ("Nao foi possivel remover a chave {0}: {1}" -f $k, $_.Exception.Message)
            }
        }
    }

    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        $children = @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)
        foreach ($child in $children) {
            $props = Get-ItemProperty -LiteralPath $child.PSPath -ErrorAction SilentlyContinue
            if (-not $props -or -not $props.DisplayName) { continue }
            $isEdge = $props.DisplayName -like 'Microsoft Edge*'
            $isWv2 = $props.DisplayName -like '*WebView2*'
            if ($isEdge -and -not $isWv2) {
                Write-Log -Message ("Removendo entrada de desinstalacao: {0}" -f $props.DisplayName)
                try {
                    Remove-Item -LiteralPath $child.PSPath -Recurse -Force -ErrorAction Stop
                    Write-Log -Level OK -Message "Entrada removida."
                }
                catch {
                    Write-Log -Level WARN -Message ("Nao foi possivel remover a entrada: {0}" -f $_.Exception.Message)
                }
            }
            elseif ($isWv2 -and $RemoveWebView2) {
                Write-Log -Message ("Removendo entrada do WebView2: {0}" -f $props.DisplayName)
                try {
                    Remove-Item -LiteralPath $child.PSPath -Recurse -Force -ErrorAction Stop
                    Write-Log -Level OK -Message "Entrada removida."
                }
                catch {
                    Write-Log -Level WARN -Message ("Nao foi possivel remover a entrada: {0}" -f $_.Exception.Message)
                }
            }
        }
    }
}

function Get-ExtProgid {
    param([string]$Ext)
    $uc = "HKCU:\Software\Microsoft\Windows\Shell\Associations\FileExts\$Ext\UserChoice"
    if (Test-Path $uc) {
        $p = Get-ItemProperty -LiteralPath $uc -ErrorAction SilentlyContinue
        if ($p -and $p.Progid) { return $p.Progid }
    }
    $path = "Registry::HKEY_CLASSES_ROOT\$Ext"
    if (Test-Path $path) {
        $key = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
        if ($key) { return $key.GetValue('') }
    }
    return $null
}

function Set-EdgeAssociations {
    param([string]$TargetProgid)
    if (-not $TargetProgid) {
        Write-Log -Level WARN -Message "Nenhum navegador alternativo detectado; nao alterei as associacoes."
        return
    }
    foreach ($ext in @('.htm', '.html')) {
        $current = Get-ExtProgid -Ext $ext
        if ($current -and -not (Test-EdgeProgid $current)) {
            Write-Log -Message ("Associacao {0} ja nao e do Edge ({1}); mantendo." -f $ext, $current)
            continue
        }
        Write-Log -Message ("Definindo {0} para {1}" -f $ext, $TargetProgid)
        try {
            Set-ItemProperty -LiteralPath ("Registry::HKEY_CLASSES_ROOT\$ext") -Name '(default)' -Value $TargetProgid -ErrorAction Stop
            Write-Log -Level OK -Message ("Associacao {0} atualizada." -f $ext)
        }
        catch {
            Write-Log -Level WARN -Message ("Nao foi possivel atualizar {0}: {1}" -f $ext, $_.Exception.Message)
        }
        $uc = "HKCU:\Software\Microsoft\Windows\Shell\Associations\FileExts\$ext\UserChoice"
        if (Test-Path $uc) {
            try {
                Remove-Item -LiteralPath $uc -Recurse -Force -ErrorAction Stop
                Write-Log -Level OK -Message ("UserChoice de {0} removido para o Windows reescolher." -f $ext)
            }
            catch {
                Write-Log -Level WARN -Message ("Nao foi possivel remover o UserChoice de {0}: {1}" -f $ext, $_.Exception.Message)
            }
        }
    }
}

function Remove-EdgeProtocol {
    $keys = @(
        'HKCU:\Software\Classes\microsoft-edge',
        'HKLM:\Software\Classes\microsoft-edge'
    )
    foreach ($k in $keys) {
        if (Test-Path $k) {
            Write-Log -Message "Removendo o tratador de protocolo microsoft-edge:"
            try {
                Remove-Item -LiteralPath $k -Recurse -Force -ErrorAction Stop
                Write-Log -Level OK -Message "Tratador removido."
            }
            catch {
                Write-Log -Level WARN -Message ("Nao foi possivel remover o tratador: {0}" -f $_.Exception.Message)
            }
        }
    }
}

function Remove-EdgeProfile {
    $paths = @(
        (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge'),
        (Join-Path $env:LOCALAPPDATA 'Microsoft\EdgeUser'),
        (Join-Path $env:PROGRAMDATA 'Microsoft\Edge')
    )
    foreach ($p in $paths) {
        if (Test-Path $p) {
            Write-Log -Level WARN -Message ("Removendo o perfil do Edge (historico, senhas, bookmarks): {0}" -f $p)
            try {
                Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction Stop
                Write-Log -Level OK -Message "Perfil removido."
            }
            catch {
                Write-Log -Level WARN -Message ("Nao foi possivel remover o perfil {0}: {1}" -f $p, $_.Exception.Message)
            }
        }
    }
}

function Remove-WebView2Runtime {
    $dirs = @(
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeWebView2Runtime'),
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeWebView')
    )
    foreach ($dir in $dirs) {
        if (Test-Path $dir) {
            Write-Log -Level WARN -Message "Removendo o WebView2 Runtime; apps que o usam podem parar de funcionar."
            try {
                Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop
                Write-Log -Level OK -Message ("Pasta do WebView2 removida: {0}" -f $dir)
            }
            catch {
                Write-Log -Level WARN -Message ("Nao foi possivel remover a pasta do WebView2 {0}: {1}" -f $dir, $_.Exception.Message)
            }
        }
    }
    $pkgs = @(Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '*WebView2*' })
    foreach ($p in $pkgs) {
        Write-Log -Message ("Removendo pacote WebView2 {0}" -f $p.PackageFullName)
        try {
            Remove-AppxPackage -Package $p.PackageFullName -ErrorAction Stop | Out-Null
            Write-Log -Level OK -Message "Pacote WebView2 removido."
        }
        catch {
            Write-Log -Level WARN -Message ("Falha ao remover o pacote WebView2: {0}" -f $_.Exception.Message)
        }
    }
}

function Get-EdgeStatus {
    $procs = @(Get-Process -Name 'msedge', 'MicrosoftEdgeUpdate' -ErrorAction SilentlyContinue)
    $info = Get-EdgeVersions
    $pkgs = Get-EdgePackages
    $tasks = @(Get-ScheduledTask | Where-Object { $_.TaskName -like '*Edge*' -or $_.TaskName -like '*MicrosoftEdge*' })
    $services = @()
    foreach ($name in @('edgeupdate', 'edgeupdatem', 'MicrosoftEdgeElevationService')) {
        if (Get-Service -Name $name -ErrorAction SilentlyContinue) { $services += $name }
    }
    $x86 = ${env:ProgramFiles(x86)}
    $extraFolders = @(
        (Join-Path $x86 'Microsoft\EdgeCore'),
        (Join-Path $x86 'Microsoft\EdgeUpdate')
    ) | Where-Object { Test-Path $_ }
    return [PSCustomObject]@{
        Processes        = $procs.Count
        EdgeBaseExists   = (Test-Path $info.Base)
        ExtraFolders     = @($extraFolders).Count
        Packages         = $pkgs.Count
        Tasks            = $tasks.Count
        Services         = $services.Count
    }
}

# ---------------------------------------------------------------------------
# Execucao
# ---------------------------------------------------------------------------

Write-Log -Message "=== Remover-Edge iniciado ==="
Write-Log -Message ("Modo: {0}" -f $(if ($Execute) { 'EXECUTAR' } else { 'SIMULACAO (nada sera alterado)' }))
Write-Log -Message ("Log: {0}" -f $Script:LogFile)

$info = Get-EdgeVersions
$edgePkgs = Get-EdgePackages
$edgeProcs = @(Get-Process -Name 'msedge' -ErrorAction SilentlyContinue)
Write-Log -Message ("Pasta Base do Edge: {0}" -f $info.Base)
Write-Log -Message ("Versao encontrada: {0}" -f $(if ($info.Versions.Count -gt 0) { $info.Versions[0].Name } else { 'nenhuma' }))
Write-Log -Message ("Pacotes Appx do Edge: {0}" -f $edgePkgs.Count)
Write-Log -Message ("Processos do Edge em execucao: {0}" -f $edgeProcs.Count)

$extraFolders = @(
    (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeCore'),
    (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeUpdate')
) | Where-Object { Test-Path $_ }
$profileExists = Test-Path (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge')
$webViewExists = Test-Path (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeWebView')
$noEdge = (-not (Test-Path $info.Base)) -and ($edgePkgs.Count -eq 0) -and ($edgeProcs.Count -eq 0) -and (@($extraFolders).Count -eq 0)
if ($PurgeProfile -and $profileExists) { $noEdge = $false }
if ($RemoveWebView2 -and $webViewExists) { $noEdge = $false }
if ($noEdge) {
    Write-Log -Level OK -Message "O Edge nao parece estar instalado. Nada a fazer."
    exit 0
}

$current = Get-UserChoiceProgid
$alternative = Get-AlternativeBrowser
$target = $alternative
if (-not $target -and $current) { $target = $current }

Write-Log -Message ("Navegador padrao atual: {0}" -f $(if ($current) { $current } else { 'desconhecido' }))
Write-Log -Message ("Navegador alternativo disponivel: {0}" -f $(if ($alternative) { $alternative } else { 'nenhum' }))

if (-not $Execute) {
    Write-Log -Message "SIMULACAO: os passos que seriam executados sao:"
    Write-Log -Message "  1. Fechar os processos do Edge."
    Write-Log -Message "  2. Rodar o desinstalador oficial, se existir, e remover o pacote Appx."
    Write-Log -Message "  3. Remover as pastas do Edge que sobrarem."
    Write-Log -Message "  4. Remover atalhos, tarefas agendadas e os servicos do Edge."
    Write-Log -Message "  5. Remover chaves de registro e ajustar .htm/.html para $target."
    if ($PurgeProfile) { Write-Log -Message "  6. Remover o perfil local do Edge (perda permanente de historico/senhas/bookmarks)." }
    else { Write-Log -Message "  6. Manter o perfil do Edge (use -PurgeProfile para apagar)." }
    if ($RemoveWebView2) { Write-Log -Message "  7. Remover o WebView2 Runtime (apps que o usam podem quebrar)." }
    else { Write-Log -Message "  7. Manter o WebView2 Runtime." }
    Write-Log -Level OK -Message "Simulacao concluida. Nada foi alterado."
    exit 0
}

if (-not (Test-Admin)) {
    Write-Log -Level ERROR -Message "Execute este script como administrador (PowerShell elevado)."
    exit 1
}

if ((Test-EdgeProgid $current) -and -not $alternative) {
    Write-Log -Level ERROR -Message "O navegador padrao e o Edge e nao ha outro navegador instalado. Instale um (Brave, Chrome ou Firefox) antes."
    exit 1
}
if (-not $target) {
    Write-Log -Level ERROR -Message "Nao foi possivel determinar um navegador de destino para as associacoes. Abortando."
    exit 1
}

try {
    Checkpoint-Computer -Description "Antes de remover o Edge" -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
    Write-Log -Level OK -Message "Ponto de restauracao criado."
}
catch {
    Write-Log -Level WARN -Message ("Nao foi possivel criar ponto de restauracao: {0}" -f $_.Exception.Message)
}

Write-Log -Message ("Criando backup em {0}" -f $Script:BackupDir)
Backup-EdgeData

Write-Log -Message "Iniciando a remocao..."
Stop-EdgeProcesses
Invoke-OfficialUninstall
Remove-EdgeAppxPackages
Remove-EdgeDirectories
Remove-EdgeAppxPackages
Remove-EdgeScheduledTasks
Remove-EdgeServices
Remove-EdgeShortcuts
Remove-EdgeRegistry
Set-EdgeAssociations -TargetProgid $target
Remove-EdgeProtocol
if ($RemoveWebView2) { Remove-WebView2Runtime }
if ($PurgeProfile) { Remove-EdgeProfile }

Start-Sleep -Seconds 2
$status = Get-EdgeStatus

Write-Log -Message "=== Verificacao ==="
Write-Log -Message ("Processos do Edge: {0}" -f $status.Processes)
Write-Log -Message ("Pasta do Edge existe: {0}" -f $status.EdgeBaseExists)
Write-Log -Message ("Pastas extras do Edge: {0}" -f $status.ExtraFolders)
Write-Log -Message ("Pacotes Appx do Edge: {0}" -f $status.Packages)
Write-Log -Message ("Tarefas com Edge: {0}" -f $status.Tasks)
Write-Log -Message ("Servicos do Edge presentes: {0}" -f $status.Services)

$leftovers = @()
if ($status.Processes -gt 0) { $leftovers += 'processos do Edge em execucao' }
if ($status.EdgeBaseExists) { $leftovers += 'pasta do Edge ainda existe' }
if ($status.ExtraFolders -gt 0) { $leftovers += 'pastas extras do Edge ainda existem' }
if ($status.Packages -gt 0) { $leftovers += 'pacotes Appx do Edge ainda registrados' }
if ($status.Tasks -gt 0) { $leftovers += 'tarefas agendadas com Edge' }

if ($leftovers.Count -eq 0) {
    Write-Log -Level OK -Message "Remocao concluida: nada de Edge foi detectado entre processos, pasta, pacotes e tarefas."
    Write-Log -Message "Reinicie o computador e rode este script de novo para confirmar que o Windows Update nao reinstalou o Edge."
    Write-Log -Message "Lembre-se de que nao e possivel garantir 'zero rastro' absoluto: historicos do Windows, Prefetch e registros de atualizacao podem conter residuos."
    exit 0
}

foreach ($item in $leftovers) { Write-Log -Level WARN -Message ("Restou: {0}" -f $item) }
Write-Log -Level ERROR -Message "A remocao nao ficou completa. Revise o log e a pasta de backup."
exit 2

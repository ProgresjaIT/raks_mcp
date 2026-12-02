param([Parameter(Mandatory = $true)][string]$Payload)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$ProgressPreference = 'SilentlyContinue'

function Get-RaksWindows {
    $targetIds = @(Get-Process -Name 'RaksSQL' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
    if ($targetIds.Count -eq 0) { return }
    $root = [System.Windows.Automation.AutomationElement]::RootElement
    foreach ($processId in $targetIds) {
        $condition = [System.Windows.Automation.PropertyCondition]::new(
            [System.Windows.Automation.AutomationElement]::ProcessIdProperty, [int]$processId)
        foreach ($element in $root.FindAll([System.Windows.Automation.TreeScope]::Children, $condition)) {
            try {
                $current = $element.Current
                if ($current.NativeWindowHandle -ne 0 -and -not $current.IsOffscreen) {
                    [pscustomobject]@{
                        id = '{0}:{1}' -f $processId, $current.NativeWindowHandle
                        title = $current.Name
                        element = $element
                    }
                }
            } catch [System.Windows.Automation.ElementNotAvailableException] { continue }
        }
    }
}

function Get-RaksControls($Element, [int]$ProcessId) {
    $walker = [System.Windows.Automation.TreeWalker]::RawViewWalker
    $pending = [System.Collections.Generic.Queue[object]]::new()
    $pending.Enqueue(@{ element = $Element; depth = 0 })
    $visited = 0
    while ($pending.Count -gt 0 -and $visited -lt 600) {
        $item = $pending.Dequeue()
        $node = $item.element
        $visited += 1
        try {
            $info = $node.Current
            if ($info.ProcessId -ne $ProcessId -or $info.IsPassword) { continue }
            if ($item.depth -lt 12) {
                $child = $walker.GetFirstChild($node)
                $queued = 0
                while ($null -ne $child -and ($visited + $pending.Count) -lt 600 -and $queued -lt 600) {
                    $pending.Enqueue(@{ element = $child; depth = $item.depth + 1 })
                    $queued += 1
                    $child = $walker.GetNextSibling($child)
                }
            }
            if ($info.IsOffscreen) { continue }
            $type = $info.ControlType.ProgrammaticName -replace '^ControlType\.', ''
            $id = $node.GetRuntimeId() -join '.'
            if (-not $id) { continue }
            [pscustomobject]@{
                id = $id
                name = [string]$info.Name
                type = $type
                automationId = [string]$info.AutomationId
                class = [string]$info.ClassName
                enabled = [bool]$info.IsEnabled
                depth = $item.depth
                patterns = @($node.GetSupportedPatterns() | ForEach-Object { $_.ProgrammaticName -replace 'PatternIdentifiers\.Pattern$', '' })
                element = $node
            }
        } catch [System.Windows.Automation.ElementNotAvailableException] { continue }
    }
}

function Invoke-Navigation($Control) {
    $label = "$($Control.name) $($Control.automationId)" -replace '[&_]', ''
    if ($label -match '(?i)usu[n\u0144w]|skas|kasuj|zapisz|zatwierd|ksi[e\u0119]guj|wystaw|wy[\u015bs]lij|delete|remove|save|commit|post|submit|send|anuluj') {
        throw 'Ta kontrolka moze zmieniac dane. MCP sluzy do nawigacji.'
    }
    $node = $Control.element
    $pattern = $null
    if ($node.TryGetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern, [ref]$pattern) -and
        $pattern.Current.ExpandCollapseState -ne [System.Windows.Automation.ExpandCollapseState]::LeafNode) {
        if ($pattern.Current.ExpandCollapseState -eq [System.Windows.Automation.ExpandCollapseState]::Expanded) {
            $pattern.Collapse()
            return 'collapsed'
        }
        $pattern.Expand()
        return 'expanded'
    }
    if ($Control.type -in @('TabItem', 'TreeItem', 'ListItem', 'DataItem', 'MenuItem') -and
        $node.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$pattern)) {
        $pattern.Select()
        return 'selected'
    }
    $navigationButton = $Control.type -in @('Button', 'SplitButton') -and
        $label -match '(?i)otw[o\u00f3]rz|podgl[a\u0105]d|poka[z\u017c]|szuk|filtr|nast[e\u0119]pn|poprzedn|wstecz|open|view|show|search|filter|next|previous|back'
    if (($Control.type -in @('MenuItem', 'Hyperlink') -or $navigationButton) -and $Control.name.Trim() -and
        $node.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pattern)) {
        $pattern.Invoke()
        return 'invoked'
    }
    throw 'Ta kontrolka nie udostepnia obslugiwanej operacji nawigacji w Windows UI Automation.'
}

function Invoke-Request($Request) {
    $windows = @(Get-RaksWindows)
    if ($Request.operation -eq 'windows') {
        return @{
            windows = @($windows | Select-Object id, title)
            message = if ($windows.Count -eq 0) { 'Brak widocznych okien RAKSSQL w tej sesji Windows.' } else { $null }
        }
    }
    $window = $windows | Where-Object id -CEQ $Request.windowId | Select-Object -First 1
    if (-not $window) { throw 'Okno RAKS jest niedostepne. Odswiez liste raks_windows.' }
    $processId = [int]($window.id.Split(':')[0])
    $controls = @(Get-RaksControls $window.element $processId)
    if ($Request.operation -eq 'inspect') {
        if ($Request.query) {
            $query = [string]$Request.query
            $controls = @($controls | Where-Object {
                ("$($_.name) $($_.type) $($_.automationId) $($_.class)").IndexOf(
                    $query, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
            })
        }
        return @{
            windowId = $window.id
            title = $window.title
            matching = $controls.Count
            truncated = $controls.Count -gt $Request.limit
            controls = @($controls | Select-Object -First $Request.limit id, name, type, automationId, class, enabled, depth, patterns)
        }
    }
    $control = $controls | Where-Object id -CEQ $Request.controlId | Select-Object -First 1
    if (-not $control -or -not $control.enabled) { throw 'Kontrolka jest niedostepna. Odswiez widok przez raks_inspect.' }
    if ($Request.operation -eq 'navigate') {
        return @{ action = (Invoke-Navigation $control); controlId = $control.id }
    }
    if ($Request.operation -eq 'search') {
        $label = "$($control.name) $($control.automationId)" -replace '[&_]', ''
        $value = $null
        if ($control.type -ne 'Edit' -or $label -notmatch '(?i)szuk|wyszuk|filtr|search|filter|find' -or
            -not $control.element.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$value) -or
            $value.Current.IsReadOnly) {
            throw 'Ta kontrolka nie jest rozpoznanym, edytowalnym polem wyszukiwania.'
        }
        $value.SetValue([string]$Request.text)
        return @{ action = 'search_text_set'; controlId = $control.id }
    }
    throw 'Nieznana operacja.'
}

try {
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    $request = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Payload)) | ConvertFrom-Json
    $data = Invoke-Request $request
    @{ ok = $true; data = $data } | ConvertTo-Json -Depth 8 -Compress
} catch {
    @{ ok = $false; error = $_.Exception.Message } | ConvertTo-Json -Compress
}

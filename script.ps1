<#
.SYNOPSIS
	xyOps PowerShell event plugin - Executes PowerShell commands within the xyOps environment.

.NOTES
	Author:         Nick Dollimount
	Copyright:      2026
	Purpose:        xyOps PowerShell event plugin
	Features:       - Cross-platform compatibility
                    - Comprehensive helper functions for xyOps integration
					
	Please see the README.md file for full documentation of each function, including examples.
#>

class XyOpsPluginException : System.Exception {
	[string]$Code
	[string]$Stage
	[object]$Details

	XyOpsPluginException([string]$message) : base($message) {
		$this.Code = 'XYOPS_PLUGIN_ERROR'
		$this.Stage = 'Execution'
	}

	XyOpsPluginException([string]$message, [System.Exception]$innerException)
	: base($message, $innerException) {
		$this.Code = 'XYOPS_PLUGIN_ERROR'
		$this.Stage = 'Execution'
	}

	XyOpsPluginException([string]$message, [string]$code, [string]$stage, [object]$details, [System.Exception]$innerException)
	: base($message, $innerException) {
		$this.Code = if ($code) { $code } else { 'XYOPS_PLUGIN_ERROR' }
		$this.Stage = if ($stage) { $stage } else { 'Execution' }
		$this.Details = $details
	}
}

# MARK: New-xyOpsErrorRecord
function New-XyOpsErrorRecord {
	[CmdletBinding()]
	param (
		[Parameter(Mandatory)][string]$Message,
		[Parameter()][string]$ErrorId = 'XyOpsPluginError',
		[Parameter()][System.Management.Automation.ErrorCategory]$Category = [System.Management.Automation.ErrorCategory]::NotSpecified,
		[Parameter()][ValidateSet('Configuration', 'Execution')][string]$Stage = 'Execution',
		[Parameter()][string]$Code = 'XYOPS_PLUGIN_ERROR',
		[Parameter()][object]$TargetObject = $null,
		[Parameter()][object]$Details = $null,
		[Parameter()][System.Management.Automation.ErrorRecord]$InnerErrorRecord = $null,
		[Parameter()][System.Exception]$InnerException = $null
	)

	$rootException = if ($InnerException) {
		$InnerException
	}
 elseif ($InnerErrorRecord) {
		$InnerErrorRecord.Exception
	}
 else {
		$null
	}

	$Exception = [XyOpsPluginException]::new(
		$Message,
		$Code,
		$Stage,
		$Details,
		$rootException
	)

	return [System.Management.Automation.ErrorRecord]::new(
		$Exception,
		$ErrorId,
		$Category,
		$TargetObject
	)
}

# MARK: Invoke-xyOpsRestApi
function Invoke-xyOpsRestApi {
	[CmdletBinding(DefaultParameterSetName = 'BySecretVariable')]
	param(
		[Parameter(Mandatory = $true, Position = 0)][string]$Endpoint,
		[Parameter(Mandatory = $false)][ValidateSet('GET', 'POST', 'PUT', 'PATCH', 'DELETE')][string]$Method = 'GET',
		[Parameter(Mandatory = $false, ParameterSetName = 'BySecretVariable')][string]$ApiKeyVariableName = $xyOps.params.bucketapikeyvariable,
		[Parameter(Mandatory = $true, ParameterSetName = 'DirectKey')][string]$ApiKey,
		[Parameter(Mandatory = $false)][hashtable]$Query,
		[Parameter(Mandatory = $false)][object]$Body,
		[Parameter(Mandatory = $false)][hashtable]$Form,
		[Parameter(Mandatory = $false)][string]$ContentType = 'application/json',
		[Parameter(Mandatory = $false)][hashtable]$Headers = @{},
		[Parameter(Mandatory = $false)][string]$OutFilename,
		[Parameter(Mandatory = $false)][string]$ErrorMessage = 'There was a problem communicating with the xyOps API.',
		[Parameter(Mandatory = $false)][System.Management.Automation.ErrorCategory]$ErrorCategory = [System.Management.Automation.ErrorCategory]::ReadError,
		[Parameter(Mandatory = $false)][switch]$NoHalt
	)

	if ([string]::IsNullOrWhiteSpace($xyOps.base_url)) {
		$errorRecord = New-XyOpsErrorRecord `
			-Message 'xyOps base URL is not available in job context.' `
			-ErrorId 'MissingBaseUrl' `
			-Category ([System.Management.Automation.ErrorCategory]::InvalidOperation) `
			-Stage 'Configuration' `
			-Code 'XYOPS_MISSING_BASE_URL' `
			-TargetObject '$xyOps.base_url'

		if ($NoHalt) {
			Write-xyOpsError $errorRecord
			return $null
		}
		Write-xyOpsError $errorRecord -Halt
	}

	$resolvedApiKey = $null
	if ($PSCmdlet.ParameterSetName -eq 'DirectKey') {
		$resolvedApiKey = $ApiKey
	}
	else {
		if ([string]::IsNullOrEmpty($xyOps.Secrets)) {
			$errorRecord = New-XyOpsErrorRecord `
				-Message 'No secrets have been assigned to this plugin or event. API access is unavailable.' `
				-ErrorId 'MissingSecrets' `
				-Category ([System.Management.Automation.ErrorCategory]::ObjectNotFound) `
				-Stage 'Configuration' `
				-Code 'XYOPS_MISSING_SECRETS' `
				-TargetObject '$xyOps.Secrets'

			if ($NoHalt) {
				Write-xyOpsError $errorRecord
				return $null
			}
			Write-xyOpsError $errorRecord -Halt
		}

		if ([string]::IsNullOrWhiteSpace($ApiKeyVariableName)) {
			$errorRecord = New-XyOpsErrorRecord `
				-Message 'No API key secret variable name was provided or configured.' `
				-ErrorId 'MissingApiKeyVariable' `
				-Category ([System.Management.Automation.ErrorCategory]::InvalidArgument) `
				-Stage 'Configuration' `
				-Code 'XYOPS_MISSING_API_KEY_VAR' `
				-TargetObject '$ApiKeyVariableName'

			if ($NoHalt) {
				Write-xyOpsError $errorRecord
				return $null
			}
			Write-xyOpsError $errorRecord -Halt
		}

		$resolvedApiKey = $xyOps.secrets."$ApiKeyVariableName"
		if ([string]::IsNullOrWhiteSpace($resolvedApiKey)) {
			$errorRecord = New-XyOpsErrorRecord `
				-Message "Secret '$ApiKeyVariableName' was not found or is empty." `
				-ErrorId 'InvalidSecret' `
				-Category ([System.Management.Automation.ErrorCategory]::ObjectNotFound) `
				-Stage 'Configuration' `
				-Code 'XYOPS_INVALID_SECRET' `
				-TargetObject $ApiKeyVariableName

			if ($NoHalt) {
				Write-xyOpsError $errorRecord
				return $null
			}
			Write-xyOpsError $errorRecord -Halt
		}
	}

	$baseUri = $xyOps.base_url.TrimEnd('/')
	$cleanEndpoint = $Endpoint.TrimStart('/')
	$apiUri = "$baseUri/$cleanEndpoint"

	if ($Query -and $Query.Count -gt 0) {
		$encodedPairs = foreach ($key in $Query.Keys) {
			if ($null -ne $Query[$key] -and [string]$Query[$key] -ne '') {
				$encodedKey = [System.Uri]::EscapeDataString([string]$key)
				$encodedVal = [System.Uri]::EscapeDataString([string]$Query[$key])
				"$encodedKey=$encodedVal"
			}
		}
		if ($encodedPairs) {
			$separator = $apiUri.Contains('?') ? '&' : '?'
			$apiUri = "$apiUri$separator$($encodedPairs -join '&')"
		}
	}

	$mergedHeaders = @{}
	foreach ($key in $Headers.Keys) {
		$mergedHeaders[$key] = $Headers[$key]
	}
	$mergedHeaders['X-API-KEY'] = $resolvedApiKey

	$requestSplat = @{
		Uri     = $apiUri
		Method  = $Method
		Headers = $mergedHeaders
	}

	if ($Form) {
		$requestSplat['Form'] = $Form
	}
	elseif ($null -ne $Body) {
		if ($Body -is [string]) {
			$requestSplat['Body'] = $Body
		}
		else {
			$requestSplat['Body'] = ($Body | ConvertTo-Json -Depth 100)
		}
		if ($ContentType) {
			$requestSplat['ContentType'] = $ContentType
		}
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput "[Invoke-xyOpsRestApi] $Method $apiUri" -Level debug) : $null

	try {
		if ($PSBoundParameters.ContainsKey('OutFilename') -and -not [string]::IsNullOrWhiteSpace($OutFilename)) {
			Invoke-RestMethod @requestSplat -OutFile "./$($OutFilename)"
		}
		else {
			return Invoke-RestMethod @requestSplat
		}
	}
	catch {
		$statusCode = $null
		if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
			$statusCode = [int]$_.Exception.Response.StatusCode
		}

		$errorRecord = New-XyOpsErrorRecord `
			-Message $ErrorMessage `
			-ErrorId 'APIError' `
			-Category $ErrorCategory `
			-Stage 'Execution' `
			-Code 'XYOPS_API_ERROR' `
			-TargetObject $apiUri `
			-Details @{
			Method     = $Method
			Endpoint   = "/$cleanEndpoint"
			StatusCode = $statusCode
		} `
			-InnerErrorRecord $_

		if ($NoHalt) {
			Write-xyOpsError $errorRecord
			return $null
		}

		Write-xyOpsError $errorRecord -Halt
	}
}

# MARK: Send-xyOpsOutput
function Send-xyOpsOutput {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, ValueFromPipeline = $true)][object]$InputObject
	)

	process {
		try {
			Write-Information -MessageData (($InputObject -is [string]) ? $InputObject : ($InputObject | ConvertTo-Json -Depth 100 -Compress)) -InformationAction Continue -OutBuffer 0
		}
		catch {
			$errorRecord = New-XyOpsErrorRecord `
				-Message 'Invalid data type.' `
				-ErrorId 'InvalidData' `
				-Category ([System.Management.Automation.ErrorCategory]::InvalidData) `
				-Stage 'Execution' `
				-Code 'XYOPS_INVALID_DATA' `
				-TargetObject '$InputObject'

			throw $errorRecord
		}
	}
}

# MARK: Write-xyOpsJobOutput
function Write-xyOpsJobOutput {
	[CmdletBinding(DefaultParameterSetName = 'notStyled')]
	param(
		[Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)][AllowEmptyString()][string]$Message,
		[Parameter(Mandatory = $false)][ValidateSet('info', 'warning', 'error', 'critical', 'debug')][string]$Level = 'info',
		[Parameter(Mandatory = $false)][switch]$Halt = $false,
		[Parameter(Mandatory = $true, ParameterSetName = 'styled')]
		[Parameter(Mandatory = $false, ParameterSetName = 'notStyled')]
		[ValidateSet('black', 'red', 'green', 'yellow', 'blue', 'purple', 'cyan', 'white')][string]$Color,
		[Parameter(Mandatory = $false, ParameterSetName = 'styled')]
		[ValidateSet('regular', 'bold', 'underline', 'background', 'highIntensity', 'boldHighIntensity', 'highIntensityBackground')][string]$Style,
		[Parameter(Mandatory = $false)][switch]$LogOnly
	)

	process {
		if ([string]::IsNullOrEmpty($Message)) { return }

		$timestamp = [System.DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss:ffff')
		$logMessage = "$(($enableLogTime) ? "[$($timestamp)] " : '')[$($Level)] $($Message)"

		if ($Level -in 'warning', 'error', 'critical' -and -not $LogOnly.IsPresent) {
			Set-xyOpsJobResult -Status $Level -Description $Message
		}

		if (![string]::IsNullOrWhiteSpace($Color)) {
			if ([string]::IsNullOrEmpty($Style)) {
				$Style = 'regular'
			}
			$ANSIOutput = "`e$($ansiStyleMap["$($Style)"]["$($Color)"])$($logMessage)`e[0m"
		}
 
		if ([string]::IsNullOrWhiteSpace($Color)) {
			switch ($Level) {
				'info' {
					$ANSIOutput = $logMessage
					break
				}
				'warning' {
					$ANSIOutput = "`e[0;33m$($logMessage)`e[0m"
					break
				}
				'error' {
					$ANSIOutput = "`e[0;31m$($logMessage)`e[0m"
					break
				}
				'critical' {
					$ANSIOutput = "`e[0;35m$($logMessage)`e[0m"
					break
				}
				'debug' {
					$ANSIOutput = "`e[0;36m$($logMessage)`e[0m"
					break
				}
			}
		}

		Send-xyOpsOutput $ANSIOutput

		if ($Halt) {
			$Script:halted = $true
			$errorRecord = New-XyOpsErrorRecord `
				-Message "Script halted by request.`n$($Message)" `
				-ErrorId 'ScriptHalted' `
				-Category ([System.Management.Automation.ErrorCategory]::NotSpecified) `
				-Stage 'Execution' `
				-Code 'XYOPS_SCRIPT_HALTED' `
				-TargetObject $null

			throw $errorRecord
		}
	}
}

# MARK: Write-xyOpsError
function Write-xyOpsError {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0, ValueFromPipeline)][System.Management.Automation.ErrorRecord]$ErrorRecord,
		[Parameter(Mandatory = $false)][switch]$Halt,
		[Parameter(Mandatory = $false)][switch]$NoDataProtection
	)

	process {
		$null = $enableDebug ? (Write-xyOpsJobOutput '[Write-xyOpsError] Processing reported error...' -Level debug) : $null
	
		if ($Halt.IsPresent) {
			$Script:halted = $true
			if ($NoDataProtection.IsPresent) {
				$Script:NoDataProtectionOnHalt = $true
			}
			throw $errorRecord
		}
		else {
			if ($NoDataProtection.IsPresent) {
				$ErrorRecord | Format-List * -Force | Out-String -Width 4096 | Write-xyOpsJobOutput -Level error
			}
			else {
				$ErrorRecord | Format-List * -Force | Out-String -Width 4096 | Protect-xyOpsSensitiveText | Write-xyOpsJobOutput -Level error
			}
		}
	
		$null = $enableDebug ? (Write-xyOpsJobOutput '[Write-xyOpsError] Processing reported error... Complete' -Level debug) : $null
	}
}

# MARK: Send-xyOpsProgress
function Send-xyOpsProgress {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0)][decimal]$Percent,
		[Parameter(Mandatory = $false, Position = 1)][string]$Status
	)
	
	$dataObject = [pscustomobject]@{
		xy       = 1
		progress = $Percent / 100
		status   = $Status
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsProgress] Sending job progress:`n$($dataObject | ConvertTo-Json -Depth 100)" -Level debug) : $null

	Send-xyOpsOutput $dataObject
}

# MARK: Send-xyOpsStatus
function Send-xyOpsStatus {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0)][string]$Status
	)

	$dataObject = [pscustomobject]@{
		xy     = 1
		status = $Status
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsStatus] Sending job status:`n$($dataObject | ConvertTo-Json -Depth 100)" -Level debug) : $null
	
	Send-xyOpsOutput $dataObject
}

# MARK: New-Filename
function New-Filename {
	param(
		[Parameter(Mandatory = $true, Position = 0)][string]$Filetype,
		[Parameter(Mandatory = $false, Position = 1)][string]$Prefix
	)

	if ($Filetype -notmatch '^[a-zA-Z0-9]+$') {
		$errorRecord = New-XyOpsErrorRecord `
			-Message "Invalid Filetype '$($Filetype)'. Filetype can only contain alphanumeric characters." `
			-ErrorId 'InvalidFiletype' `
			-Category ([System.Management.Automation.ErrorCategory]::InvalidData) `
			-Stage 'Execution' `
			-Code 'XYOPS_INVALID_FILETYPE' `
			-TargetObject '$Filetype'

		Write-xyOpsError $errorRecord
		return $null
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput '[New-Filename] Generating a new filename...' -Level debug) : $null
	
	if ($Prefix.IsPresent) {
		$prefix = $Prefix -replace ' ', '_'
	}

	$guid = (New-Guid).Guid
	
	$filename = "$((![string]::IsNullOrEmpty($prefix)) ? "$($prefix)_" : $null)$($guid).$($fileType)"
	
	$null = $enableDebug ? (Write-xyOpsJobOutput '[New-Filename] Generating a new filename... Complete' -Level debug) : $null

	return $filename
}

# MARK: Send-xyOpsFile
function Send-xyOpsFile {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, ValueFromPipeline = $true)][string]$Filename
	)

	$null = $enableDebug ? (Write-xyOpsJobOutput '[Send-xyOpsFile] Adding file to job output list...' -Level debug) : $null
	
	$null = $enableDebug ? (Write-xyOpsJobOutput '[Send-xyOpsFile] Checking if file exists...' -Level debug) : $null

	$file = @(Get-ChildItem $Filename -ErrorAction SilentlyContinue)
	if ($file) {
		if ($file.Size -gt 0) {
			$null = $filesToUpload.add($Filename)
			$null = $enableDebug ? (Write-xyOpsJobOutput '[Send-xyOpsFile] File contains data; file added to job output list.' -Level debug) : $null
		}
		else {
			$errorRecord = New-XyOpsErrorRecord `
				-Message "The file is 0 bytes.`npath: $($Filename)" `
				-ErrorId 'EmptyFile' `
				-Category ([System.Management.Automation.ErrorCategory]::InvalidData) `
				-Stage 'Execution' `
				-Code 'XYOPS_EMPTY_FILE' `
				-TargetObject '$file'

			Write-xyOpsError $errorRecord

		}
	}
 else {
		$null = $enableDebug ? (Write-xyOpsJobOutput '[Send-xyOpsFile] Checking if file exists... DOES NOT EXIST' -Level debug) : $null
		$errorRecord = New-XyOpsErrorRecord `
			-Message "The file does not exist.`npath: $($Filename)" `
			-ErrorId 'FileNotFound' `
			-Category ([System.Management.Automation.ErrorCategory]::ObjectNotFound) `
			-Stage 'Execution' `
			-Code 'XYOPS_FILE_NOT_FOUND' `
			-TargetObject '$file'

		Write-xyOpsError $errorRecord
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput '[Send-xyOpsFile] Adding file to job output list... Complete' -Level debug) : $null
}

# MARK: Send-xyOpsPerf
function Send-xyOpsPerf {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, ValueFromPipeline = $true)][hashtable]$Metrics,
		[Parameter(Mandatory = $false)][int]$Scale
	)

	$dataObject = [pscustomobject]@{
		xy   = 1
		perf = $Metrics
	}
	
	if ($Scale) {
		$dataObject.perf['scale'] = $Scale
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsPerf] Sending performance data to job output:`n$($dataObject | ConvertTo-Json -Depth 100)" -Level debug) : $null
	
	Send-xyOpsOutput $dataObject
}

# MARK: Send-xyOpsLabel
function Send-xyOpsLabel {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, ValueFromPipeline = $true)][string]$Label
	)

	$dataObject = [pscustomobject]@{
		xy    = 1
		label = $Label
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsLabel] Setting job label:`n$($dataObject | ConvertTo-Json -Depth 100)" -Level debug) : $null
	
	Send-xyOpsOutput $dataObject
}

# MARK: Send-xyOpsData
function Send-xyOpsData {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, ValueFromPipeline = $true)][object]$Data
	)

	$dataObject = [pscustomobject]@{
		xy   = 1
		data = $Data
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsData] Sending data for xyOps processing:`n$($dataObject | ConvertTo-Json -Depth 100)" -Level debug) : $null
	
	Send-xyOpsOutput $dataObject
}

# MARK: Send-xyOpsWorkflowData
function Send-xyOpsWorkflowData {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0)][string]$Key,
		[Parameter(Mandatory = $true, Position = 1)][object]$Data
	)

	$dataObject = [pscustomobject]@{
		xy           = 1
		workflowData = @{
			"$($Key)" = $Data
		}
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsWorkflowData] Sending workflow data for xyOps processing:`n$($dataObject | ConvertTo-Json -Depth 100)" -Level debug) : $null
	
	Send-xyOpsOutput $dataObject
}

# MARK: Send-xyOpsTable
function Send-xyOpsTable {
	[CmdletBinding(DefaultParameterSetName = 'ObjectData')]
	param(
		[Parameter(Mandatory = $true, ParameterSetName = 'ObjectData', Position = 0, ValueFromPipeline)]
		[object[]]$InputObject,

		[Parameter(Mandatory = $true, ParameterSetName = 'ArrayData')]
		[array]$Rows,

		[Parameter(Mandatory = $true, ParameterSetName = 'ArrayData')]
		[array]$Header,

		[Parameter(Mandatory = $false, ParameterSetName = 'ObjectData')]
		[Parameter(Mandatory = $false, ParameterSetName = 'ArrayData')]
		[string]$Title,

		[Parameter(Mandatory = $false, ParameterSetName = 'ObjectData')]
		[Parameter(Mandatory = $false, ParameterSetName = 'ArrayData')]
		[string]$Caption,

		[Parameter(Mandatory = $false, ParameterSetName = 'ObjectData')]
		[Parameter(Mandatory = $false, ParameterSetName = 'ArrayData')]
		[Parameter(Mandatory = $true, ParameterSetName = 'DeleteData')]
		[ValidatePattern(
			'^[A-Za-z0-9_]+$',
			ErrorMessage = 'Only alphanumberic characters and underscores are allowed.'
		)][string]$SectionId,

		[Parameter(Mandatory = $false, ParameterSetName = 'ObjectData')]
		[Parameter(Mandatory = $false, ParameterSetName = 'ArrayData')]
		[switch]$Append,

		[Parameter(Mandatory = $false, ParameterSetName = 'DeleteData')]
		[switch]$Delete
	)

	begin {
		if ($PSBoundParameters.ContainsKey('Delete')) {
			$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsTable] Deleting table section from job output with Id '$($SectionId)'." -Level debug) : $null
			Send-xyOpsOutput ([pscustomobject]@{
					xy       = 1
					sections = @(
						@{
							id     = $SectionId
							delete = $true
						}
					)
				})

			return
		}

		$section = @{}
		$section['type'] = 'table'

		$rowsFromInputObject = [System.Collections.Generic.List[object]]::new()

		if ($Title) {
			$section['title'] = $Title 
		}

		if ($Caption) {
			$section['caption'] = $Caption 
		}

		if ($PSBoundParameters.ContainsKey('Append')) {
			$section['append'] = $true
		}

		if (!$PSBoundParameters.ContainsKey('SectionId')) {
			while ($true) {
				$tempSectionId = (New-Guid).Guid -replace '-', '_'
				if ($sectionIdsInUse -notcontains $tempSectionId) {
					$sectionIdsInUse.Add($tempSectionId)
					$SectionId = $tempSectionId
					break
				}
			}
		}

		$section['id'] = $SectionId
	}

	process {
		if ($PSBoundParameters.ContainsKey('Delete')) { return }

		if ($InputObject.Count -eq 1) {
			if ($InputObject[0] -is [pscustomobject]) {
				$rowsFromInputObject.Add(@($InputObject[0].PSObject.Properties.Value))
			}
			elseif ($InputObject[0] -is [hashtable]) {
				$rowsFromInputObject.Add(@($InputObject[0].Values))
			}
		}
		if ($InputObject.Count -gt 1) {
			foreach ($row in $InputObject) {
				if ($row -is [pscustomobject]) {
					$rowsFromInputObject.Add(@($row.PSObject.Properties.Value))
				}
				elseif ($row -is [hashtable]) {
					$rowsFromInputObject.Add(@($row.Values))
				}
			}
		}
	}
	
	end {
		if ($PSBoundParameters.ContainsKey('Delete')) { return }

		if ($InputObject) {
			$section['rows'] = $rowsFromInputObject
			if ($InputObject[0] -is [pscustomobject]) {
				$section['header'] = @($InputObject[0].PSObject.Properties.Name)
			}
			elseif ($InputObject[0] -is [hashtable]) {
				$section['header'] = @($InputObject[0].Keys)
			}
			
		}
		else {
			if ($Header) {
				$section['header'] = $Header 
			}

			$section['rows'] = $Rows
		}

		$dataObject = [pscustomobject]@{
			xy       = 1
			sections = @(
				$section
			)
		}

		$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsTable] Sending table to job output:`n$($dataObject | ConvertTo-Json -Depth 100)" -Level debug) : $null
		
		Send-xyOpsOutput $dataObject
	}
	
	
}

# MARK: Send-xyOpsHtml
function Send-xyOpsHtml {
	[CmdletBinding(DefaultParameterSetName = 'SendData')]
	param(
		[Parameter(Mandatory = $true, ParameterSetName = 'SendData')]
		[string]$Content,

		[Parameter(Mandatory = $false, ParameterSetName = 'SendData')]
		[string]$Title,

		[Parameter(Mandatory = $false, ParameterSetName = 'SendData')]
		[string]$Caption,

		[Parameter(Mandatory = $false, ParameterSetName = 'SendData')]
		[Parameter(Mandatory = $true, ParameterSetName = 'DeleteData')]
		[ValidatePattern(
			'^[A-Za-z0-9_]+$',
			ErrorMessage = 'Only alphanumberic characters and underscores are allowed.'
		)][string]$SectionId,

		[Parameter(Mandatory = $false, ParameterSetName = 'SendData')]
		[switch]$Append,

		[Parameter(Mandatory = $false, ParameterSetName = 'DeleteData')]
		[switch]$Delete
	)

	if ($PSBoundParameters.ContainsKey('Delete')) {
		$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsHtml] Deleting HTML section from job output with Id '$($SectionId)'." -Level debug) : $null
		Send-xyOpsOutput ([pscustomobject]@{
				xy       = 1
				sections = @(
					@{
						id     = $SectionId
						delete = $true
					}
				)
			})

		return
	}
		
	$section = @{}
	$section['type'] = 'html'

	if ($Title) {
		$section['title'] = $Title 
	}

	if ($Caption) {
		$section['caption'] = $Caption 
	}

	if ($PSBoundParameters.ContainsKey('Append')) {
		$section['append'] = $true
	}

	if (!$PSBoundParameters.ContainsKey('SectionId')) {
		while ($true) {
			$tempSectionId = (New-Guid).Guid -replace '-', '_'
			if ($sectionIdsInUse -notcontains $tempSectionId) {
				$sectionIdsInUse.Add($tempSectionId)
				$SectionId = $tempSectionId
				break
			}
		}
	}

	$section['id'] = $SectionId

	$section['content'] = $Content
	
	$dataObject = [pscustomobject]@{
		xy       = 1
		sections = @(
			$section
		)
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsHtml] Sending html to job output:`n$($dataObject | ConvertTo-Json -Depth 100)" -Level debug) : $null

	Send-xyOpsOutput $dataObject
}

# MARK: Send-xyOpsText
function Send-xyOpsText {
	[CmdletBinding(DefaultParameterSetName = 'SendData')]
	param(
		[Parameter(Mandatory = $true, ParameterSetName = 'SendData')]
		[string]$Content,

		[Parameter(Mandatory = $false, ParameterSetName = 'SendData')]
		[string]$Title,

		[Parameter(Mandatory = $false, ParameterSetName = 'SendData')]
		[string]$Caption,

		[Parameter(Mandatory = $false, ParameterSetName = 'SendData')]
		[Parameter(Mandatory = $true, ParameterSetName = 'DeleteData')]
		[ValidatePattern(
			'^[A-Za-z0-9_]+$',
			ErrorMessage = 'Only alphanumberic characters and underscores are allowed.'
		)][string]$SectionId,

		[Parameter(Mandatory = $false, ParameterSetName = 'SendData')]
		[switch]$Append,

		[Parameter(Mandatory = $false, ParameterSetName = 'DeleteData')]
		[switch]$Delete
	)

	if ($PSBoundParameters.ContainsKey('Delete')) {
		$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsText] Deleting text section from job output with Id '$($SectionId)'." -Level debug) : $null
		Send-xyOpsOutput ([pscustomobject]@{
				xy       = 1
				sections = @(
					@{
						id     = $SectionId
						delete = $true
					}
				)
			})

		return
	}

	$section = @{}
	$section['type'] = 'text'

	if ($Title) {
		$section['title'] = $Title 
	}

	if ($Caption) {
		$section['caption'] = $Caption 
	}

	if ($PSBoundParameters.ContainsKey('Append')) {
		$section['append'] = $true
	}

	if (!$PSBoundParameters.ContainsKey('SectionId')) {
		while ($true) {
			$tempSectionId = (New-Guid).Guid -replace '-', '_'
			if ($sectionIdsInUse -notcontains $tempSectionId) {
				$sectionIdsInUse.Add($tempSectionId)
				$SectionId = $tempSectionId
				break
			}
		}
	}

	$section['id'] = $SectionId

	$section['content'] = $Content

	$dataObject = [pscustomobject]@{
		xy       = 1
		sections = @(
			$section
		)
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsText] Sending text to job output:`n$($dataObject | ConvertTo-Json -Depth 100)" -Level debug) : $null

	Send-xyOpsOutput $dataObject
}

# MARK: Send-xyOpsMarkdown
function Send-xyOpsMarkdown {
	[CmdletBinding(DefaultParameterSetName = 'SendData')]
	param(
		[Parameter(Mandatory = $true, ParameterSetName = 'SendData')]
		[string]$Content,

		[Parameter(Mandatory = $false, ParameterSetName = 'SendData')]
		[string]$Title,

		[Parameter(Mandatory = $false, ParameterSetName = 'SendData')]
		[string]$Caption,

		[Parameter(Mandatory = $false, ParameterSetName = 'SendData')]
		[Parameter(Mandatory = $true, ParameterSetName = 'DeleteData')]
		[ValidatePattern(
			'^[A-Za-z0-9_]+$',
			ErrorMessage = 'Only alphanumberic characters and underscores are allowed.'
		)][string]$SectionId,

		[Parameter(Mandatory = $false, ParameterSetName = 'SendData')]
		[switch]$Append,

		[Parameter(Mandatory = $false, ParameterSetName = 'DeleteData')]
		[switch]$Delete
	)

	if ($PSBoundParameters.ContainsKey('Delete')) {
		$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsMarkdown] Deleting markdown section from job output with Id '$($SectionId)'." -Level debug) : $null
		Send-xyOpsOutput ([pscustomobject]@{
				xy       = 1
				sections = @(
					@{
						id     = $SectionId
						delete = $true
					}
				)
			})

		return
	}

	$section = @{}
	$section['type'] = 'markdown'

	if ($Title) {
		$section['title'] = $Title 
	}

	if ($Caption) {
		$section['caption'] = $Caption 
	}

	if ($PSBoundParameters.ContainsKey('Append')) {
		$section['append'] = $true
	}

	if (!$PSBoundParameters.ContainsKey('SectionId')) {
		while ($true) {
			$tempSectionId = (New-Guid).Guid -replace '-', '_'
			if ($sectionIdsInUse -notcontains $tempSectionId) {
				$sectionIdsInUse.Add($tempSectionId)
				$SectionId = $tempSectionId
				break
			}
		}
	}

	$section['id'] = $SectionId

	$section['content'] = $Content

	$dataObject = [pscustomobject]@{
		xy       = 1
		sections = @(
			$section
		)
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsMarkdown] Sending markdown to job output:`n$($dataObject | ConvertTo-Json -Depth 100)" -Level debug) : $null
		
	Send-xyOpsOutput $dataObject
}

# MARK: Get-xyOpsInputFiles
function Get-xyOpsInputFiles {
	$files = [System.Collections.Generic.List[object]]::new()

	foreach ($file in $xyOps.input.files) {
		$files.Add($file)
	}
	
	return , $files
}

# MARK: Get-xyOpsBucketFile
function Get-xyOpsBucketFile {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0)][string]$BucketId,
		[Parameter(Mandatory = $true, Position = 1)][string]$Filename,
		[Parameter(Mandatory = $false, Position = 2)][string]$OutFilename
	)

	$null = $enableDebug ? (Write-xyOpsJobOutput '[Get-xyOpsBucketFile] Retrieving bucket data.' -Level debug) : $null

	$bucketData = Invoke-xyOpsRestApi `
		-Endpoint '/api/app/get_bucket/v1' `
		-Method 'GET' `
		-Query @{ id = $BucketId } `
		-ErrorMessage 'There was a problem retrieving the specified bucket details.'

	if ([string]::IsNullOrEmpty($bucketData.files)) {
		Write-xyOpsJobOutput 'There are no files in specified bucket.'
		return
	}

	$filePath = $bucketData.files.Where({ $_.filename -eq $Filename }).path

	if ([string]::IsNullOrEmpty($filePath)) {
		Write-xyOpsJobOutput 'The requested file does not exist in the specified bucket.'
		return
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput '[Get-xyOpsBucketFile] Downloading bucket file.' -Level debug) : $null

	$null = Invoke-xyOpsRestApi `
		-Endpoint $filePath `
		-Method 'GET' `
		-Query @{ id = $BucketId } `
		-ErrorMessage 'There was a problem downloading the bucket file.' `
		-OutFilename (($OutFilename) ? $OutFilename : $Filename)
}

# MARK: Add-xyOpsBucketFile
function Add-xyOpsBucketFile {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0)][string]$BucketId,
		[Parameter(Mandatory = $true, Position = 1)][string]$Filename
	)

	$null = $enableDebug ? (Write-xyOpsJobOutput '[Add-xyOpsBucketFile] Uploading file to bucket.' -Level debug) : $null

	$null = Invoke-xyOpsRestApi `
		-Endpoint '/api/app/upload_bucket_files/v1' `
		-Method 'POST' `
		-Query @{ id = $BucketId } `
		-Form @{ file = (Get-Item -Path $Filename) } `
		-ErrorMessage 'There was an issue uploading the file.'

	Write-xyOpsJobOutput "File [$($Filename)] uploaded to Bucket [$($BucketId)]."
}

# MARK: Remove-xyOpsBucketFile
function Remove-xyOpsBucketFile {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0)][string]$BucketId,
		[Parameter(Mandatory = $true, Position = 1)][string]$Filename
	)

	$null = $enableDebug ? (Write-xyOpsJobOutput '[Remove-xyOpsBucketFile] Deleting bucket file.' -Level debug) : $null

	$null = Invoke-xyOpsRestApi `
		-Endpoint '/api/app/delete_bucket_file/v1' `
		-Method 'POST' `
		-Body @{ id = $BucketId; filename = $Filename } `
		-ErrorMessage 'There was a problem deleting the bucket file.' `
		-OutFilename (($OutFilename) ? $OutFilename : $Filename)

	Write-xyOpsJobOutput "File [$($Filename)] was deleted from Bucket [$($BucketId)]."
}

# MARK: Get-xyOpsBucketData
function Get-xyOpsBucketData {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0)][string]$BucketId
	)

	$null = $enableDebug ? (Write-xyOpsJobOutput '[Get-xyOpsBucketData] Retrieving bucket data.' -Level debug) : $null

	$bucketData = Invoke-xyOpsRestApi `
		-Endpoint '/api/app/get_bucket/v1' `
		-Method 'GET' `
		-Query @{ id = $BucketId } `
		-ErrorMessage 'There was a problem retrieving the specified bucket data.'

	return $bucketData.data
}

# MARK: Set-xyOpsBucketData
function Set-xyOpsBucketData {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0)][string]$BucketId,
		[Parameter(Mandatory = $true, Position = 1)][string]$Key,
		[Parameter(Mandatory = $true, Position = 2)][object]$InputObject
	)

	$null = $enableDebug ? (Write-xyOpsJobOutput '[Set-xyOpsBucketData] Setting bucket data.' -Level debug) : $null
	
	$null = Invoke-xyOpsRestApi `
		-Endpoint '/api/app/write_bucket_data/v1' `
		-Method 'POST' `
		-Query @{ id = $BucketId } `
		-Body @{
		data = [PSCustomObject]@{
			"$($Key)" = $InputObject
		}
	} `
		-ErrorMessage 'There was an issue updating the bucket data.'

	Write-xyOpsJobOutput "Bucket [$($BucketId)] data updated."
}

# MARK: Clear-xyOpsBucket
function Clear-xyOpsBucket {
	[CmdletBinding(DefaultParameterSetName = 'All')]
	param(
		[Parameter(Mandatory = $true, Position = 0)][string]$BucketId,
		[Parameter(Mandatory = $true, ParameterSetName = 'FilesOnly')][switch]$FilesOnly,
		[Parameter(Mandatory = $true, ParameterSetName = 'DataOnly')][switch]$DataOnly,
		[Parameter(Mandatory = $true, ParameterSetName = 'All')][switch]$All
	)

	$null = $enableDebug ? (Write-xyOpsJobOutput '[Clear-xyOpsBucket] Clearing bucket data.' -Level debug) : $null
	$null = Invoke-xyOpsRestApi `
		-Endpoint '/api/app/empty_bucket/v1' `
		-Method 'POST' `
		-Query @{ id = $BucketId } `
		-Body @{
		files = ($FilesOnly -or $All) ? $true : $false
		data  = ($DataOnly -or $All) ? $true : $false
	} `
		-ErrorMessage 'There was an issue clearing the bucket data.'
	Write-xyOpsJobOutput "Bucket [$($BucketId)] data cleared [$($PSBoundParameters.ContainsKey('FilesOnly') ? 'Files Only' : $null)$($PSBoundParameters.ContainsKey('DataOnly') ? 'Data Only' : $null)$($PSBoundParameters.ContainsKey('All') ? 'Files and Data' : $null)]."
}

# MARK: Get-xyOpsCache
function Get-xyOpsCache {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0)][string]$Key
	)
		
	if ([string]::IsNullOrEmpty($xyOps.Secrets)) {
		$errorRecord = New-XyOpsErrorRecord `
			-Message 'No secrets have been assigned to this plugin or event. Bucket access is currently unavailable.' `
			-ErrorId 'MissingSecrets' `
			-Category ([System.Management.Automation.ErrorCategory]::ObjectNotFound) `
			-Stage 'Execution' `
			-Code 'XYOPS_MISSING_SECRETS' `
			-TargetObject '$xyOps.Secrets'
			
		Write-xyOpsError $errorRecord -Halt
	}
		
	$cacheBucketId = $xyOps.secrets."$($xyOps.params.cachebucketidvariable)"
		
	$null = $enableDebug ? (Write-xyOpsJobOutput '[Get-xyOpsCache] Retrieving cache data.' -Level debug) : $null
	
	$bucketData = Get-xyOpsBucketData -BucketId $cacheBucketId
	$cacheData = $bucketData."$($Key)"
	return $cacheData
}

# MARK: Set-xyOpsCache
function Set-xyOpsCache {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0)][string]$Key,
		[Parameter(Mandatory = $true, Position = 1)][object]$InputObject
	)

	if ([string]::IsNullOrEmpty($xyOps.Secrets)) {
		$errorRecord = New-XyOpsErrorRecord `
			-Message 'No secrets have been assigned to this plugin or event. Bucket access is currently unavailable.' `
			-ErrorId 'MissingSecrets' `
			-Category ([System.Management.Automation.ErrorCategory]::ObjectNotFound) `
			-Stage 'Execution' `
			-Code 'XYOPS_MISSING_SECRETS' `
			-TargetObject '$xyOps.Secrets'
			
		Write-xyOpsError $errorRecord -Halt
	}
		
	$cacheBucketId = $xyOps.secrets."$($xyOps.params.cachebucketidvariable)"
		
	$null = $enableDebug ? (Write-xyOpsJobOutput '[Get-xyOpsCache] Setting cache data.' -Level debug) : $null

	Set-xyOpsBucketData -BucketId $cacheBucketId -Key $Key -InputObject $InputObject

	Write-xyOpsJobOutput "Cache updated [$($Key)]."
}

# MARK: Clear-xyOpsCache
function Clear-xyOpsCache {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0)][array]$Keys
	)

	if ([string]::IsNullOrEmpty($xyOps.Secrets)) {
		$errorRecord = New-XyOpsErrorRecord `
			-Message 'No secrets have been assigned to this plugin or event. Bucket access is currently unavailable.' `
			-ErrorId 'MissingSecrets' `
			-Category ([System.Management.Automation.ErrorCategory]::ObjectNotFound) `
			-Stage 'Execution' `
			-Code 'XYOPS_MISSING_SECRETS' `
			-TargetObject '$xyOps.Secrets'

		Write-xyOpsError $errorRecord -Halt
	}

	$cacheBucketId = $xyOps.secrets."$($xyOps.params.cachebucketidvariable)"

	foreach ($Key in $Keys) {
		Set-xyOpsBucketData -BucketId $cacheBucketId -Key $Key -InputObject @{}
		Write-xyOpsJobOutput "Cache cleared [$($Key)]."
	}
}

# MARK: Get-xyOpsParam
function Get-xyOpsParam {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $false)][string]$Name,
		[Parameter(Mandatory = $false)][switch]$Workflow
	)

	# If no name specified, display all parameters
	if ([string]::IsNullOrEmpty($Name)) {
		$paramList = [System.Collections.Generic.List[object]]::new()
		
		# Collect xyOps params
		if ($Workflow) {
			if ($xyOps.workflow.params) {
				foreach ($param in $xyOps.workflow.params.PSObject.Properties) {
					[void]$paramList.Add([PSCustomObject]@{
							Source = 'Workflow'
							Name   = $param.Name
							Value  = $param.Value
						})
				}
			}
		}
		else {
			if ($xyOps.params) {
				foreach ($param in $xyOps.params.PSObject.Properties) {
					[void]$paramList.Add([PSCustomObject]@{
							Source = 'Job'
							Name   = $param.Name
							Value  = $param.Value
						})
				}
			}
		}
		
		return , $paramList
	}

	if ($Workflow) {
		if ($Name -in $xyOps.workflow.params.PSObject.Properties.Name) {
			return $xyOps.workflow.params."$($Name)"
		}
	}
 else {
		if ($Name -in $xyOps.params.PSObject.Properties.Name) {
			return $xyOps.params."$($Name)"
		}
	}
	
	return $null
}

# MARK: Get-xyOpsTags
function Get-xyOpsTags {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $false, Position = 0)][System.Collections.Generic.List[string]]$Tags,
		[Parameter(Mandatory = $false)][switch]$Indexed
	)

	$null = $enableDebug ? (Write-xyOpsJobOutput '[Get-xyOpsTags] Retrieving xyOps tags.' -Level debug) : $null

	$allTags = (Invoke-xyOpsRestApi `
			-Endpoint '/api/app/get_tags/v1' `
			-Method 'GET' `
			-ErrorMessage 'There was an issue retrieving tags.').rows

	if ($Tags) {
		if ($Indexed.IsPresent) {
			$returnTagsIndexed = @{}

			foreach ($tag in $allTags) {
				if ($tag.title -in $Tags) {
					$returnTagsIndexed["$($tag.title)"] = $tag
				}
			}

			return $returnTagsIndexed
		}
		else {
			$returnTags = [System.Collections.Generic.List[object]]::new()
	
			foreach ($tag in $allTags) {
				if ($tag.title -in $Tags) {
					[void]$returnTags.Add($tag)
				}
			}

			return , $returnTags
		}

	}

	if ($Indexed.IsPresent) {
		$allTagsIndexed = @{}

		foreach ($tag in $allTags) {
			$allTagsIndexed["$($tag.title)"] = $tag
		}

		return $allTagsIndexed
	}
 else {
		$returnTags = [System.Collections.Generic.List[object]]::new()
	
		foreach ($tag in $allTags) {
			[void]$returnTags.Add($tag)
		}

		return , $returnTags
	}
}

# MARK: Send-xyOpsTags
function Send-xyOpsTags {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0)][System.Collections.Generic.List[string]]$Tags
	)

	$systemTags = Get-xyOpsTags

	$pushTags = [System.Collections.Generic.List[object]]::new()

	foreach ($tag in $Tags) {
		switch ($tag) {
			{ $_ -in $systemTags.title } {
				$pushTags.Add(($systemTags.Find({ $args.title -eq $tag })).id)
				break
			}
			{ $_ -in $systemTags.id } {
				$pushTags.Add($tag)
				break
			}
			default {
				$errorRecord = New-XyOpsErrorRecord `
					-Message "[Send-xyOpsTags] The tag '$($tag)' does not exist. Create the tag under [Scheduler > Tags]." `
					-ErrorId 'InvalidData' `
					-Category ([System.Management.Automation.ErrorCategory]::InvalidData) `
					-Stage 'Execution' `
					-Code 'XYOPS_INVALID_TAG' `
					-TargetObject $null `

				Write-xyOpsError $errorRecord -Halt
			}
		}
	}

	$dataObject = [pscustomobject]@{
		xy   = 1
		push = @{
			tags = $pushTags
		}
	}
	
	$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsTags] Sending job tags:`n$($dataObject | ConvertTo-Json -Depth 100)" -Level debug) : $null

	Send-xyOpsOutput $dataObject
}

# MARK: Send-xyOpsEmail
function Send-xyOpsEmail {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true)][array]$To,
		[Parameter(Mandatory = $false)][string]$From,
		[Parameter(Mandatory = $true)][string]$Subject,
		[Parameter(Mandatory = $true)][string]$Body,
		[Parameter(Mandatory = $false)][array]$CC,
		[Parameter(Mandatory = $false)][array]$BCC,
		[Parameter(Mandatory = $false)][string]$Title,
		[Parameter(Mandatory = $false)][string]$ButtonLabel,
		[Parameter(Mandatory = $false)][string]$ButtonUri,
		[Parameter(Mandatory = $false)][ValidateSet('low', 'normal', 'high')][string]$Importance = 'normal',
		[Parameter(Mandatory = $false)][array]$Attachments
	)

	if ([string]::IsNullOrEmpty($xyOps.Secrets)) {
		$errorRecord = New-XyOpsErrorRecord `
			-Message 'No secrets have been assigned to this plugin or event. Email access is currently unavailable.' `
			-ErrorId 'MissingSecrets' `
			-Category ([System.Management.Automation.ErrorCategory]::ObjectNotFound) `
			-Stage 'Execution' `
			-Code 'XYOPS_MISSING_SECRETS' `
			-TargetObject '$xyOps.Secrets'

		Write-xyOpsError $errorRecord -Halt
	}

	if ([string]::IsNullOrEmpty($xyOps.params.sendemailapikeyvariable)) {
		$errorRecord = New-XyOpsErrorRecord `
			-Message 'The ''Send Email API Key Variable Name'' parameter is not set. Email access is currently unavailable.' `
			-ErrorId 'MissingApiKeyVariable' `
			-Category ([System.Management.Automation.ErrorCategory]::ObjectNotFound) `
			-Stage 'Execution' `
			-Code 'XYOPS_MISSING_PARAM_VAR' `
			-TargetObject '$xyOps.params.sendemailapikeyvariable'

		Write-xyOpsError $errorRecord -Halt
	}

	$formData = @{
		json = @{
			to      = $To -join ','
			subject = $Subject
			body    = $Body
			cc      = $CC -join ','
			bcc     = $BCC -join ','
			title   = $Title
			button  = (-not [string]::IsNullOrEmpty($ButtonLabel) -and -not [string]::IsNullOrEmpty($ButtonUri)) ? "$($ButtonLabel) | $($ButtonUri)" : $null
			headers = @{
				Importance          = $Importance
				'X-MSMail-Priority' = switch ($Importance) {
					'low' {
						5 
					}
					'normal' {
						3 
					}
					'high' {
						1 
					}
				}
				'X-Priority'        = switch ($Importance) {
					'low' {
						5 
					}
					'normal' {
						3 
					}
					'high' {
						1 
					}
				}
			}
		}
	}
	
	if (![string]::IsNullOrEmpty($From)) {
		$formData.json['from'] = $From
	}
	$formData.json = $formData.json | ConvertTo-Json -Depth 100

	if ($Attachments.Count -gt 0) {
		$counter = 0
		foreach ($attachment in $Attachments) {
			$counter++
			$formData["file$($counter)"] = (Get-Item -Path $attachment)
		}
	}
	
	$null = $enableDebug ? (Write-xyOpsJobOutput "[Send-xyOpsEmail] Email form data: $($formData.json)" -Level debug) : $null

	$null = Invoke-xyOpsRestApi `
		-Endpoint '/api/app/send_email/v1' `
		-Method 'POST' `
		-Form $formData `
		-ApiKeyVariableName $xyOps.params.sendemailapikeyvariable `
		-ErrorMessage 'There was an issue sending the email.'

	Write-xyOpsJobOutput 'Email Sent'
}

# MARK: Set-xyOpsJobResult
function Set-xyOpsJobResult {
	param(
		[Parameter(Mandatory = $true, Position = 0)][ValidateSet('success', 'warning', 'error', 'critical')][string]$Status,
		[Parameter(Mandatory = $true, Position = 2)][string]$Description
	)

	$null = $enableDebug ? (Write-xyOpsJobOutput '[Set-xyOpsJobResult] Setting job status' -Level debug) : $null
	switch ($Status) {
		'success' {
			if ($jobStatus.Status -in @($xyOpsJobStatusEnum.success)) {
				$jobStatus.Description = $Description
			}
			break
		}
		'warning' {
			if ($jobStatus.Status -in @($xyOpsJobStatusEnum.Success, $xyOpsJobStatusEnum.Warning)) {
				$jobStatus.Status = $xyOpsJobStatusEnum.Warning
				$jobStatus.Description = $Description
			}
			break
		}
		'error' {
			if ($jobStatus.Status -in @($xyOpsJobStatusEnum.Success, $xyOpsJobStatusEnum.Warning, $xyOpsJobStatusEnum.Error)) {
				$jobStatus.Status = $xyOpsJobStatusEnum.Error
				$jobStatus.Description = $Description
			}
			break
		}
		'critical' {
			if ($jobStatus.Status -in @($xyOpsJobStatusEnum.Success, $xyOpsJobStatusEnum.Warning, $xyOpsJobStatusEnum.Error, $xyOpsJobStatusEnum.Critical)) {
				$jobStatus.Status = $xyOpsJobStatusEnum.Critical
				$jobStatus.Description = $Description
			}
			break
		}
	}
}

# MARK: Push-xyOpsAction
function Push-xyOpsAction {
	[CmdletBinding(DefaultParameterSetName = $null)]
	param(
		[Parameter(Mandatory = $true)][ValidateSet('instant', 'complete', 'success', 'error', 'user', 'warning', 'critical', 'abort', 'tag', 'continue' )][string]$Condition,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_Email')][switch]$Email,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_WebHook')][switch]$WebHook,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_RunEvent')][switch]$RunEvent,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_Channel')][switch]$Channel,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_Snapshot')][switch]$Snapshot,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_Ticket')][switch]$Ticket,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_Plugin')][switch]$Plugin,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_SuspendJob')][switch]$SuspendJob,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_DisableEvent')][switch]$DisableEvent,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_DeleteEvent')][switch]$DeleteEvent,
		[Parameter(Mandatory = $false, ParameterSetName = 'type_Email')][string[]]$EmailUsers,
		[Parameter(Mandatory = $false, ParameterSetName = 'type_Email')][string[]]$EmailAddresses,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_WebHook')][string]$WebHookId,
		[Parameter(Mandatory = $false, ParameterSetName = 'type_WebHook')][string]$WebHookText,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_RunEvent')][string]$RunEventId,
		[Parameter(Mandatory = $false, ParameterSetName = 'type_RunEvent')][object]$RunEventParams,
		[Parameter(Mandatory = $false, ParameterSetName = 'type_RunEvent')][switch]$RunEventIncludeOutput,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_Channel')][string]$ChannelId,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_Ticket')][ValidateSet('issue', 'feature', 'release', 'change', 'maintenance', 'question', 'other')][string]$TicketType,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_Ticket')][string[]]$TicketAssignees,
		[Parameter(Mandatory = $false, ParameterSetName = 'type_Ticket')][string[]]$TicketTags,
		[Parameter(Mandatory = $false, ParameterSetName = 'type_Ticket')][datetime]$TicketDue,
		[Parameter(Mandatory = $true, ParameterSetName = 'type_Plugin')][string]$PluginId,
		[Parameter(Mandatory = $false, ParameterSetName = 'type_Plugin')][object]$PluginParams,
		[Parameter(Mandatory = $false, ParameterSetName = 'type_SuspendJob')][string[]]$SuspendJobUsers,
		[Parameter(Mandatory = $false, ParameterSetName = 'type_SuspendJob')][string[]]$SuspendJobEmailAddresses,
		[Parameter(Mandatory = $false, ParameterSetName = 'type_SuspendJob')][string]$SuspendJobWebHookId,
		[Parameter(Mandatory = $false, ParameterSetName = 'type_SuspendJob')][string]$SuspendJobWebHookText,
		[Parameter(Mandatory = $false)][string]$ConditionTag
	)
	
	if ($Condition -eq 'tag' -and !$ConditionTag) {
		$errorRecord = New-XyOpsErrorRecord `
			-Message "Using the 'tag' condition requires supplying the tag in the -ConditionTag parameter." `
			-ErrorId 'MissingConditionTag' `
			-Category ([System.Management.Automation.ErrorCategory]::InvalidArgument) `
			-Stage 'Execution' `
			-Code 'XYOPS_MISSING_CONDITION_TAG' `
			-TargetObject '$ConditionTag'

		Write-xyOpsError $errorRecord -Halt
	}

	if ($Condition -eq 'tag') {
		$systemTags = Get-xyOpsTags

		switch ($ConditionTag) {
			{ $_ -in $systemTags.title } {
				$conditionTagId = ($systemTags.Find({ $args.title -eq $ConditionTag })).id
				break
			}
			{ $_ -in $systemTags.id } {
				$conditionTagId = $ConditionTag
				break
			}
			default {
				$errorRecord = New-XyOpsErrorRecord `
					-Message "The tag '$($ConditionTag)' does not exist. Create the tag under [Scheduler > Tags]." `
					-ErrorId 'InvalidTag' `
					-Category ([System.Management.Automation.ErrorCategory]::ObjectNotFound) `
					-Stage 'Execution' `
					-Code 'XYOPS_INVALID_TAG' `
					-TargetObject '$ConditionTag'

				Write-xyOpsError $errorRecord -Halt
				break
			}
		}
	}

	$actionHash = @{
		enabled   = $true
		condition = ($Condition -eq 'tag') ? "tag:$($conditionTagId)" : $Condition
	}

	if ($Email.IsPresent) {
		if (!$EmailUsers -and !$EmailAddresses) {
			$errorRecord = New-XyOpsErrorRecord `
				-Message 'Please specify at least one user using the -EmailUsers parameter or at least one email address using the -EmailAddresses parameter.' `
				-ErrorId 'MissingRecipients' `
				-Category ([System.Management.Automation.ErrorCategory]::InvalidArgument) `
				-Stage 'Execution' `
				-Code 'XYOPS_MISSING_RECIPIENTS' `
				-TargetObject $null

			Write-xyOpsError $errorRecord -Halt
		}

		$actionHash['type'] = 'email'
		if ($EmailUsers) {
			$actionHash['users'] = $EmailUsers
		}
		if ($EmailAddresses) {
			$actionHash['email'] = $EmailAddresses -join ', '
		}
	}

	if ($WebHook.IsPresent) {
		$actionHash['type'] = 'web_hook'
		$actionHash['web_hook'] = $WebHookId
		if ($WebHookText) {
			$actionHash['text'] = $WebHookText 
		}
	}
	
	if ($RunEvent.IsPresent) {
		$actionHash['type'] = 'run_event'
		$actionHash['event_id'] = $RunEventId
		if ($RunEventParams) {
			$actionHash['params'] = $RunEventParams 
		}
		if ($RunEventIncludeOutput.IsPresent) {
			$actionHash['include_output'] = $true
		}
	}

	if ($Channel.IsPresent) {
		$actionHash['type'] = 'channel'
		$actionHash['channel_id'] = $ChannelId
	}
	
	if ($Snapshot.IsPresent) {
		$actionHash['type'] = 'snapshot'
	}
	
	if ($Ticket.IsPresent) {
		$actionHash['type'] = 'ticket'
		$actionHash['ticket_type'] = $TicketType
		$actionHash['ticket_assignees'] = $TicketAssignees
		if ($TicketTags) {
			if (!$systemTags) {
				$systemTags = Get-xyOpsTags
			}

			$pushTags = [System.Collections.Generic.List[object]]::new()

			foreach ($tag in $TicketTags) {
				switch ($tag) {
					{ $_ -in $systemTags.title } {
						$pushTags.Add(($systemTags.Find({ $args.title -eq $tag })).id)
						break
					}
					{ $_ -in $systemTags.id } {
						$pushTags.Add($tag)
						break
					}
					default {
						$errorRecord = New-XyOpsErrorRecord `
							-Message "The tag '$($ConditionTag)' does not exist. Create the tag under [Scheduler > Tags]." `
							-ErrorId 'InvalidTag' `
							-Category ([System.Management.Automation.ErrorCategory]::ObjectNotFound) `
							-Stage 'Execution' `
							-Code 'XYOPS_INVALID_TAG' `
							-TargetObject '$ConditionTag'

						Write-xyOpsError $errorRecord -Halt
						break
					}
				}
			}
			$actionHash['ticket_tags'] = $pushTags
		}
		if ($TicketDue) {
			$actionHash['ticket_due'] = [System.DateTimeOffset]::new($TicketDue).ToUnixTimeSeconds()   
		}
	}
	
	if ($Plugin.IsPresent) {
		$actionHash['type'] = 'plugin'
		$actionHash['plugin_id'] = $PluginId
		if ($PluginParams) {
			$actionHash['params'] = $PluginParams
		}
	}

	if ($SuspendJob.IsPresent) {
		$actionHash['type'] = 'suspend'
		if ($SuspendJobUsers) {
			$actionHash['users'] = $SuspendJobUsers
		}
		if ($SuspendJobEmailAddresses) {
			$actionHash['email'] = $SuspendJobEmailAddresses -join ', '
		}
		if ($SuspendJobWebHookId) {
			$actionHash['web_hook'] = $SuspendJobWebHookId
		}
		if ($SuspendJobWebHookText) {
			$actionHash['text'] = $SuspendJobWebHookText
		}
	}

	if ($DisableEvent.IsPresent) {
		$actionHash['type'] = 'disable'
	}

	if ($DeleteEvent.IsPresent) {
		$actionHash['type'] = 'delete'
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput "[Push-xyOpsAction] Pushing Action:`n$($actionHash | ConvertTo-Json -Depth 100)" -Level debug) : $null

	Send-xyOpsOutput @{
		xy   = 1
		push = @{
			actions = @($actionHash)
		}
	}
}

# MARK: Protect-xyOpsSensitiveText
function Protect-xyOpsSensitiveText {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
		[AllowEmptyString()][string]$Text,

		[Parameter()][string[]]$SensitiveName = @(
			'Authorization', 'Proxy-Authorization', 'WWW-Authenticate',
			'X-API-Key', 'ApiKey', 'Api-Key', 'X-Auth-Token',
			'Cookie', 'Set-Cookie', 'Password', 'Secret', 'ClientSecret', 'Client-Secret'
		),

		[Parameter()][string]$Mask
	)

	process {
		if ([string]::IsNullOrEmpty($xyOps.params.globaltextprotectionmask)) {
			$null = $enableDebug ? (Write-xyOpsJobOutput '[Protect-xyOpsSensitiveText] No custom mask set; using default mask.' -Level debug) : $null
			$Mask = '********'
		}
		else {
			$null = $enableDebug ? (Write-xyOpsJobOutput "[Protect-xyOpsSensitiveText] Using custom mask: $($xyOps.params.globaltextprotectionmask)" -Level debug) : $null
			$Mask = $xyOps.params.globaltextprotectionmask
		}

		if ([string]::IsNullOrEmpty($Text)) {
			return $Text 
		}

		$names = @(foreach ($name in $SensitiveName) {
				[regex]::Escape($name) 
			}) -join '|'
		$scheme = '(?<scheme>(?:Basic|Bearer|Digest|Negotiate|NTLM|OAuth|Token|AWS4-HMAC-SHA256)\s+)?'
		$safeMask = $Mask -replace '\$', '$$$$'
		$to = '${pre}${scheme}' + $safeMask

		# "Authorization": "Bearer xxx"   (JSON / quoted)
		$Text = $Text -replace "(?i)(?<pre>[""'](?:$names)[""']\s*:\s*[""'])$scheme[^""']*", $to

		# [Authorization, Bearer xxx]  /  {Authorization, xxx}   (header dictionaries)
		$Text = $Text -replace "(?i)(?<pre>[\[\{]\s*(?:$names)\s*,\s*)$scheme[^\]\}\r\n]+", $to

		# Authorization: Bearer xxx  /  Authorization = xxx   (Format-List, raw headers)
		$Text = $Text -replace "(?im)(?<pre>(?:^|[\s,\[\{\(])(?:$names)\s*[:=]\s*)$scheme[^\r\n,\]\}\)]*", $to

		return $Text
	}
}

# MARK: Begin
try {
	$sectionIdsInUse = [System.Collections.Generic.List[string]]::new()

	$ansiStyleMap = @{
		'Regular'                 = @{
			'Black'  = '[0;30m'
			'Red'    = '[0;31m'
			'Green'  = '[0;32m'
			'Yellow' = '[0;33m'
			'Blue'   = '[0;34m'
			'Purple' = '[0;35m'
			'Cyan'   = '[0;36m'
			'White'  = '[0;37m'
		}
		'Bold'                    = @{
			'Black'  = '[1;30m'
			'Red'    = '[1;31m'
			'Green'  = '[1;32m'
			'Yellow' = '[1;33m'
			'Blue'   = '[1;34m'
			'Purple' = '[1;35m'
			'Cyan'   = '[1;36m'
			'White'  = '[1;37m'
		}
		'Underline'               = @{
			'Black'  = '[4;30m'
			'Red'    = '[4;31m'
			'Green'  = '[4;32m'
			'Yellow' = '[4;33m'
			'Blue'   = '[4;34m'
			'Purple' = '[4;35m'
			'Cyan'   = '[4;36m'
			'White'  = '[4;37m'
		}
		'Background'              = @{
			'Black'  = '[40m'
			'Red'    = '[41m'
			'Green'  = '[42m'
			'Yellow' = '[43m'
			'Blue'   = '[44m'
			'Purple' = '[45m'
			'Cyan'   = '[46m'
			'White'  = '[47m'
		}
		'HighIntensity'           = @{
			'Black'  = '[0;90m'
			'Red'    = '[0;91m'
			'Green'  = '[0;92m'
			'Yellow' = '[0;93m'
			'Blue'   = '[0;94m'
			'Purple' = '[0;95m'
			'Cyan'   = '[0;96m'
			'White'  = '[0;97m'
		}
		'BoldHighIntensity'       = @{
			'Black'  = '[1;90m'
			'Red'    = '[1;91m'
			'Green'  = '[1;92m'
			'Yellow' = '[1;93m'
			'Blue'   = '[1;94m'
			'Purple' = '[1;95m'
			'Cyan'   = '[1;96m'
			'White'  = '[1;97m'
		}
		'HighIntensityBackground' = @{
			'Black'  = '[0;100m'
			'Red'    = '[0;101m'
			'Green'  = '[0;102m'
			'Yellow' = '[0;103m'
			'Blue'   = '[0;104m'
			'Purple' = '[0;105m'
			'Cyan'   = '[0;106m'
			'White'  = '[0;107m'
		}
	}

	$filesToUpload = [System.Collections.Generic.HashSet[string]]::new()

	$xyOpsJobStatusEnum = [PSCustomObject]@{
		Success  = 0
		Warning  = 'warning'
		Error    = 999
		Critical = 'critical'
	}

	# Assume status of success
	$jobStatus = [PSCustomObject]@{
		Status      = $xyOpsJobStatusEnum.Success
		Description = 'Job completed successfully!'
	}

	try {
		# Read job parameters from JSON input
		[PSCustomObject]$xyOps = ConvertFrom-Json -Depth 100 (Read-Host)
	}
	catch {
		Send-xyOpsOutput ([pscustomobject]@{
				xy          = 1
				code        = 'critical'
				description = 'FATAL ERROR.'
			})

		$errorRecord = New-XyOpsErrorRecord `
			-Message 'Unable to read host JSON from xyops Job.' `
			-ErrorId 'FatalError' `
			-Category ([System.Management.Automation.ErrorCategory]::InvalidOperation) `
			-Stage 'Configuration' `
			-Code 'XYOPS_FATAL_ERROR' `
			-TargetObject $null `
			-InnerErrorRecord $_

		Write-xyOpsError $errorRecord -Halt
	}

	$enableLogTime = $xyOps.params.logtime
	$enableDebug = $xyOps.params.enabledebuglogging
	$NoDataProtectionOnHalt = $false

	if ($xyOps.input -and ($xyOps.params.passdata -eq $true)) {
		if ($xyOps.input.data) {
			Send-xyOpsData $xyOps.input.data
		}
		else {
			Send-xyOpsData $xyOps.input
		}
	}

	# Set current directory to the working directory of the job
	Set-Location $xyOps.cwd

	# Output xyOps Json data
	if ($xyOps.params.outputxyops) {
		$formattedJson = $xyOps | ConvertTo-Json -Depth 100 | Protect-xyOpsSensitiveText -SensitiveName $xyOps.secrets.PSObject.Properties.Name
		$markdownContent = "``````json`n$($formattedJson)`n``````"
		Send-xyOpsMarkdown -Content $markdownContent -Title 'Job Data - Json'
	}

	# Output if running in Test mode
	if ($xyOps.test) {
		Write-xyOpsJobOutput 'Running in Test mode' -Level debug
	}

	# Output PowerShell Version
	Write-xyOpsJobOutput "PowerShell Version: $($PSVersionTable.PSVersion)"

	$null = $enableDebug ? (Write-xyOpsJobOutput '[MAIN] Loading module files...' -Level debug) : $null

	# Import any .psm1 module files provided from a bucket fetch action.
	if ($xyOps.params.processmodules) {
		$moduleFiles = (Get-xyOpsInputFiles).FindAll({ $args.filename -like '*.psm1' })
		foreach ($moduleFile in $moduleFiles) {
			$null = $enableDebug ? (Write-xyOpsJobOutput "[MAIN] Module file found: $((Get-ChildItem $moduleFile.filename).FullName)" -Level debug) : $null
			try {
				Write-xyOpsJobOutput "Loading module file: $($moduleFile.filename)"
				Import-Module "./$($moduleFile.filename)"
			}
			catch {
				$errorRecord = New-XyOpsErrorRecord `
					-Message 'Failed to load module.' `
					-ErrorId 'ModuleError' `
					-Category ([System.Management.Automation.ErrorCategory]::InvalidOperation) `
					-Stage 'Configuration' `
					-Code 'XYOPS_MODULE_ERROR' `
					-TargetObject '$moduleFile' `
					-InnerErrorRecord $_

				Write-xyOpsError $errorRecord -Halt
			}
		}
	}
	else {
		$null = $enableDebug ? (Write-xyOpsJobOutput '[MAIN] No module files to load' -Level debug) : $null
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput '[MAIN] Loading module files... Complete' -Level debug) : $null

	Write-xyOpsJobOutput 'Job Started'

	$null = $enableDebug ? (Write-xyOpsJobOutput '[MAIN] Checking code block...' -Level debug) : $null

	try {
		$command = [scriptblock]::create($xyOps.params.command)
	}
	catch {
		$errorRecord = New-XyOpsErrorRecord `
			-Message 'The code block provided is invalid. Please use a proper code editor to verify your script.' `
			-ErrorId 'InvalidData' `
			-Category ([System.Management.Automation.ErrorCategory]::InvalidData) `
			-Stage 'Configuration' `
			-Code 'XYOPS_INVALID_CODEBLOCK' `
			-TargetObject '$xyOps.params.command' `
			-InnerErrorRecord $_

		Write-xyOpsError $errorRecord -Halt
	}

	$null = $enableDebug ? (Write-xyOpsJobOutput '[MAIN] Checking code block... Complete' -Level debug) : $null
	
	$null = $enableDebug ? (Write-xyOpsJobOutput '[MAIN] Executing code block...' -Level debug) : $null
	& $command
}
catch {
	$errorRecord = $_

	if ($NoDataProtectionOnHalt) {
		Write-xyOpsError $errorRecord -NoDataProtection
	}
	else {
		Write-xyOpsError $errorRecord
	}
}
finally {
	$null = $enableDebug ? (Write-xyOpsJobOutput '[MAIN] Executing code block... Complete' -Level debug) : $null
	if ($filesToUpload.Count -gt 0) {
		$null = $enableDebug ? (Write-xyOpsJobOutput "[MAIN] There are $($filesToUpload.Count) files to upload to the job output." -Level debug) : $null
		$output = [pscustomobject]@{
			xy    = 1
			files = @()
		}

		if ($enableDebug) {
			foreach ($file in $filesToUpload) {
				Write-xyOpsJobOutput "[MAIN] Attaching file: $($file)" -Level debug
			}
		}

		$output.files = @(foreach ($file in $filesToUpload) {
				@{ path = $file; delete = $false }
			})

		Send-xyOpsOutput $output
	}
	
	Write-xyOpsJobOutput 'Job Finished'
	# Report status
	$null = $enableDebug ? (Write-xyOpsJobOutput '[MAIN] Reporting job status...' -Level debug) : $null
	Send-xyOpsOutput ([pscustomobject]@{
			xy          = 1
			code        = $jobStatus.Status
			description = $jobStatus.Description
		})
	$null = $enableDebug ? (Write-xyOpsJobOutput '[MAIN] Reporting job status... Complete' -Level debug) : $null
}
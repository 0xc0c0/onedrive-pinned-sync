# What the module offers to the outside. The manifest decides; these tests keep it in step
# with the Public folder, and make sure nothing from the Private folder gets out.

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    $script:ModuleFolder = Join-Path -Path (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'windows') -ChildPath 'OneDrivePinnedSync'
    $script:PublicNames = @(Get-ChildItem -Path (Join-Path -Path $script:ModuleFolder -ChildPath 'Public') -Filter '*.ps1' | ForEach-Object { $_.BaseName } | Sort-Object)
    $script:PrivateFiles = @(Get-ChildItem -Path (Join-Path -Path $script:ModuleFolder -ChildPath 'Private') -Filter '*.ps1')
}

Describe 'The module' {
    It 'lists in its manifest exactly the functions that have a file in Public' {
        $manifest = Import-PowerShellDataFile -Path (Join-Path -Path $script:ModuleFolder -ChildPath 'OneDrivePinnedSync.psd1')
        @($manifest.FunctionsToExport | Sort-Object) | Should -Be $script:PublicNames
    }

    It 'offers exactly those functions once it is imported' {
        $module = Get-Module -Name OneDrivePinnedSync
        @($module.ExportedFunctions.Keys | Sort-Object) | Should -Be $script:PublicNames
        @($module.ExportedCmdlets.Keys).Count | Should -Be 0
        @($module.ExportedAliases.Keys).Count | Should -Be 0
        @($module.ExportedVariables.Keys).Count | Should -Be 0
    }

    It 'keeps what is in Private to itself' {
        $script:PrivateFiles.Count | Should -BeGreaterThan 5
        foreach ($name in 'Invoke-WslHelper', 'Get-RemoteSetupScript', 'Read-ConsoleLine', 'Save-PinnedSyncConfigFile') {
            # Inside the module the function exists; outside it does not.
            InModuleScope OneDrivePinnedSync -Parameters @{ Name = $name } {
                Get-Command -Name $Name -CommandType Function -ErrorAction SilentlyContinue
            } | Should -Not -BeNullOrEmpty -Because "$name is one of the module's own functions"
            Get-Command -Name $name -CommandType Function -ErrorAction SilentlyContinue | Should -BeNullOrEmpty -Because "$name is not for the outside"
        }
    }

    It 'has in Public one function to a file, named like the file' {
        foreach ($name in $script:PublicNames) {
            (Get-Command -Name $name -Module OneDrivePinnedSync -ErrorAction SilentlyContinue).CommandType | Should -Be 'Function' -Because "Public/$name.ps1 should define the function $name"
        }
    }
}

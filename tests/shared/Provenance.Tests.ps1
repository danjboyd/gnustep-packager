Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Describe "Release provenance" {
  BeforeAll {
    function Assert-GpEqual {
      param(
        [object]$Actual,
        [object]$Expected,
        [string]$Message
      )

      if ($Actual -is [System.Array] -or $Expected -is [System.Array]) {
        $actualJson = ConvertTo-Json @($Actual) -Compress
        $expectedJson = ConvertTo-Json @($Expected) -Compress
        if ($actualJson -ne $expectedJson) {
          throw "$Message Expected: $expectedJson Actual: $actualJson"
        }
        return
      }

      if ($Actual -ne $Expected) {
        throw "$Message Expected: $Expected Actual: $Actual"
      }
    }

    function Assert-GpTrue {
      param(
        [bool]$Condition,
        [string]$Message
      )

      if (-not $Condition) {
        throw $Message
      }
    }

    $script:repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\\.."))
    . (Join-Path $script:repoRoot "scripts\\lib\\core.ps1")

    $script:buildId = "0123456789abcdef0123456789abcdef01234567"

    # A minimal ELF file: the header, one PT_NOTE program header, and a GNU
    # build-id note, in the given class (32 or 64 bits) and byte order.
    function New-GpTestElf {
      param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [int]$Bits = 64,
        [switch]$BigEndian,
        # The PT_NOTE segment's alignment; with 8, the descriptor follows the
        # 12-byte header and "GNU\0" at offset 16, with no padding.
        [int]$NoteAlign = 4
      )

      $bytes = [System.Collections.Generic.List[byte]]::new()
      $put = {
        param([long]$Value, [int]$Size)
        $raw = switch ($Size) {
          2 { [System.BitConverter]::GetBytes([uint16]$Value) }
          4 { [System.BitConverter]::GetBytes([uint32]$Value) }
          8 { [System.BitConverter]::GetBytes([uint64]$Value) }
        }
        if ($BigEndian) {
          [array]::Reverse($raw)
        }
        $bytes.AddRange([byte[]]$raw)
      }
      $word = if ($Bits -eq 64) { 8 } else { 4 }
      $headerSize = if ($Bits -eq 64) { 64 } else { 52 }
      $programHeaderSize = if ($Bits -eq 64) { 56 } else { 32 }
      $noteOffset = $headerSize + $programHeaderSize
      $descriptor = [byte[]]@(for ($i = 0; $i -lt $script:buildId.Length; $i += 2) { [Convert]::ToByte($script:buildId.Substring($i, 2), 16) })
      $noteSize = 12 + 4 + $descriptor.Length

      $bytes.AddRange([byte[]]@(0x7F, 0x45, 0x4C, 0x46, $(if ($Bits -eq 64) { 2 } else { 1 }), $(if ($BigEndian) { 2 } else { 1 }), 1, 0, 0, 0, 0, 0, 0, 0, 0, 0))
      & $put 3 2          # e_type: shared object
      & $put 62 2         # e_machine
      & $put 1 4          # e_version
      & $put 0 $word      # e_entry
      & $put $headerSize $word  # e_phoff
      & $put 0 $word      # e_shoff
      & $put 0 4          # e_flags
      & $put $headerSize 2
      & $put $programHeaderSize 2
      & $put 1 2          # e_phnum
      & $put 0 2
      & $put 0 2
      & $put 0 2

      if ($Bits -eq 64) {
        & $put 4 4; & $put 4 4
        & $put $noteOffset 8; & $put 0 8; & $put 0 8
        & $put $noteSize 8; & $put $noteSize 8; & $put $NoteAlign 8
      } else {
        & $put 4 4; & $put $noteOffset 4; & $put 0 4; & $put 0 4
        & $put $noteSize 4; & $put $noteSize 4; & $put 4 4; & $put $NoteAlign 4
      }

      & $put 4 4
      & $put $descriptor.Length 4
      & $put 3 4
      $bytes.AddRange([byte[]]@(0x47, 0x4E, 0x55, 0))
      $bytes.AddRange($descriptor)
      [System.IO.File]::WriteAllBytes($Path, $bytes.ToArray())
    }
  }

  Context "declared ELF names" {
    BeforeAll {
      # A minimal ELF file with one PT_LOAD, whose address differs from its file
      # offset, and a PT_DYNAMIC with the given names.
      function New-GpTestDynamicElf {
        param(
          [Parameter(Mandatory = $true)]
          [string]$Path,
          [string]$Soname,
          [string[]]$Needed = @(),
          [int]$Bits = 64,
          [switch]$BigEndian,
          [switch]$BadNameOffset
        )

        $bytes = [System.Collections.Generic.List[byte]]::new()
        $put = {
          param([long]$Value, [int]$Size)
          $raw = switch ($Size) {
            2 { [System.BitConverter]::GetBytes([uint16]$Value) }
            4 { [System.BitConverter]::GetBytes([uint32]$Value) }
            8 { [System.BitConverter]::GetBytes([uint64]$Value) }
          }
          if ($BigEndian) {
            [array]::Reverse($raw)
          }
          $bytes.AddRange([byte[]]$raw)
        }
        $word = if ($Bits -eq 64) { 8 } else { 4 }
        $headerSize = if ($Bits -eq 64) { 64 } else { 52 }
        $programHeaderSize = if ($Bits -eq 64) { 56 } else { 32 }
        $base = 0x10000

        $strings = [System.Collections.Generic.List[byte]]::new()
        $strings.Add(0)
        $entries = [System.Collections.Generic.List[long[]]]::new()
        foreach ($name in $Needed) {
          $entries.Add([long[]]@(1, $strings.Count))
          $strings.AddRange([System.Text.Encoding]::UTF8.GetBytes($name + "`0"))
        }
        if (-not [string]::IsNullOrEmpty($Soname)) {
          $entries.Add([long[]]@(14, $strings.Count))
          $strings.AddRange([System.Text.Encoding]::UTF8.GetBytes($Soname + "`0"))
        }
        if ($BadNameOffset) {
          $entries.Add([long[]]@(1, 99999))
        }
        $dynamicOffset = $headerSize + (2 * $programHeaderSize)
        $dynamicSize = ($entries.Count + 3) * 2 * $word
        $stringOffset = $dynamicOffset + $dynamicSize
        $entries.Add([long[]]@(5, ($base + $stringOffset)))
        $entries.Add([long[]]@(10, $strings.Count))
        $entries.Add([long[]]@(0, 0))
        $total = $stringOffset + $strings.Count

        $bytes.AddRange([byte[]]@(0x7F, 0x45, 0x4C, 0x46, $(if ($Bits -eq 64) { 2 } else { 1 }), $(if ($BigEndian) { 2 } else { 1 }), 1, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        & $put 3 2; & $put 62 2; & $put 1 4
        & $put 0 $word; & $put $headerSize $word; & $put 0 $word
        & $put 0 4
        & $put $headerSize 2; & $put $programHeaderSize 2; & $put 2 2
        & $put 0 2; & $put 0 2; & $put 0 2
        foreach ($segment in @(@(1, 0, $total), @(2, $dynamicOffset, $dynamicSize))) {
          $address = $base + $segment[1]
          & $put $segment[0] 4
          if ($Bits -eq 64) {
            & $put 4 4; & $put $segment[1] 8; & $put $address 8; & $put $address 8
            & $put $segment[2] 8; & $put $segment[2] 8; & $put 8 8
          } else {
            & $put $segment[1] 4; & $put $address 4; & $put $address 4
            & $put $segment[2] 4; & $put $segment[2] 4; & $put 4 4; & $put 4 4
          }
        }
        foreach ($entry in $entries) {
          & $put $entry[0] $word
          & $put $entry[1] $word
        }
        $bytes.AddRange($strings)
        [System.IO.File]::WriteAllBytes($Path, $bytes.ToArray())
      }
    }

    BeforeEach {
      $script:elfRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-provenance-elf-" + [guid]::NewGuid().ToString("N"))
      New-Item -ItemType Directory -Force -Path $script:elfRoot | Out-Null
    }

    AfterEach {
      Remove-Item -Recurse -Force $script:elfRoot -ErrorAction SilentlyContinue
    }

    It "reads the SONAME and every NEEDED entry, in order (<Bits>-bit, big-endian: <BigEndian>)" -ForEach @(
      @{ Bits = 64; BigEndian = $false }
      @{ Bits = 32; BigEndian = $true }
    ) {
      $path = Join-Path $script:elfRoot "libgnustep-gui.so.0.32.0"
      New-GpTestDynamicElf -Path $path -Soname "libgnustep-gui.so.0.32" -Needed @("libobjc.so.4.6", "libgnustep-base.so.1.31", "libc.so.6") -Bits $Bits -BigEndian:$BigEndian
      $names = Get-GpElfDynamicNames -Path $path
      $names["soname"] | Should -BeExactly "libgnustep-gui.so.0.32"
      $names["needed"] | Should -BeExactly @("libobjc.so.4.6", "libgnustep-base.so.1.31", "libc.so.6")
    }

    It "keeps a missing SONAME apart from a file with no declared names" {
      $noSoname = Join-Path $script:elfRoot "libgnustep-back-032"
      New-GpTestDynamicElf -Path $noSoname -Needed @("libobjc.so.4")
      $names = Get-GpElfDynamicNames -Path $noSoname
      $names | Should -Not -BeNullOrEmpty
      $names["soname"] | Should -BeNullOrEmpty
      ($names | ConvertTo-Json -Compress) | Should -BeExactly '{"soname":null,"needed":["libobjc.so.4"]}'

      $noNeeded = Join-Path $script:elfRoot "libBlocksRuntime.so"
      New-GpTestDynamicElf -Path $noNeeded -Soname "libBlocksRuntime.so"
      (Get-GpElfDynamicNames -Path $noNeeded | ConvertTo-Json -Compress) | Should -BeExactly '{"soname":"libBlocksRuntime.so","needed":[]}'
    }

    It "returns nothing for a file that isn't ELF, has no dynamic section, or is damaged" {
      $notElf = Join-Path $script:elfRoot "not-elf.dll"
      Set-Content -Path $notElf -Value "MZ not an ELF file"
      Get-GpElfDynamicNames -Path $notElf | Should -BeNullOrEmpty

      $noDynamic = Join-Path $script:elfRoot "static.so"
      New-GpTestElf -Path $noDynamic
      Get-GpElfDynamicNames -Path $noDynamic | Should -BeNullOrEmpty

      $damaged = Join-Path $script:elfRoot "damaged.so"
      New-GpTestDynamicElf -Path $damaged -Soname "libdamaged.so" -BadNameOffset
      Get-GpElfDynamicNames -Path $damaged | Should -BeNullOrEmpty
    }

    It "adds the names to the record beside the hash, without build machine paths" {
      $library = Join-Path $script:elfRoot "libobjc.so.4.6"
      New-GpTestDynamicElf -Path $library -Soname "libobjc.so.4.6" -Needed @("/home/builder/lib/libdispatch.so", "libc.so.6")
      Set-Content -Path (Join-Path $script:elfRoot "libobjc-4.dll") -Value "a Windows build"
      $files = @(Get-GpPayloadProvenanceFiles -PayloadRoot $script:elfRoot -LibraryPatterns @("libobjc*"))
      $record = $files | Where-Object { $_.path -eq "libobjc.so.4.6" }
      $record.sha256 | Should -BeExactly (Get-GpFileSha256 -Path $library)
      $record.PSObject.Properties["elfBuildId"] | Should -Not -BeNullOrEmpty
      $record.elfDeclared["needed"] | Should -BeExactly @("libdispatch.so", "libc.so.6")
      ($files | Where-Object { $_.path -eq "libobjc-4.dll" }).PSObject.Properties["elfDeclared"] | Should -BeNullOrEmpty
      (ConvertTo-Json @{ files = $files } -Depth 10) | Should -Not -Match "builder"
    }
  }

  It "reads the GNU build ID of 64-bit little-endian and 32-bit big-endian ELF files" {
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-provenance-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    try {
      New-GpTestElf -Path (Join-Path $root "elf64.so")
      New-GpTestElf -Path (Join-Path $root "elf32be.so") -Bits 32 -BigEndian
      New-GpTestElf -Path (Join-Path $root "elf64-align8.so") -NoteAlign 8
      Set-Content -Path (Join-Path $root "not-elf.dll") -Value "MZ not an ELF file"

      Assert-GpEqual -Actual (Get-GpElfBuildId -Path (Join-Path $root "elf64.so")) -Expected $script:buildId -Message "The 64-bit little-endian build ID should be read."
      Assert-GpEqual -Actual (Get-GpElfBuildId -Path (Join-Path $root "elf32be.so")) -Expected $script:buildId -Message "The 32-bit big-endian build ID should be read."
      Assert-GpEqual -Actual (Get-GpElfBuildId -Path (Join-Path $root "elf64-align8.so")) -Expected $script:buildId -Message "A build ID in an 8-byte-aligned note segment should be read."
      Assert-GpEqual -Actual (Get-GpElfBuildId -Path (Join-Path $root "not-elf.dll")) -Expected $null -Message "A file that isn't ELF has no build ID."
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "reads the LC_UUID of thin and universal Mach-O files, and nothing from other files" {
    # A thin little-endian Mach-O image: header, an unrelated load command,
    # then LC_UUID.
    $newSlice = {
      param([bool]$Is64, [uint32]$CpuType, [uint32]$CpuSubtype, [byte[]]$Uuid)
      $bytes = [System.Collections.Generic.List[byte]]::new()
      $put = { param([uint32]$Value) $bytes.AddRange([byte[]][System.BitConverter]::GetBytes($Value)) }
      & $put $(if ($Is64) { [uint32]0xFEEDFACFL } else { [uint32]0xFEEDFACEL })
      & $put $CpuType
      & $put $CpuSubtype
      & $put 6        # filetype: MH_DYLIB
      & $put 2        # ncmds
      & $put 40       # sizeofcmds
      & $put 0        # flags
      if ($Is64) { & $put 0 }
      & $put 0x2      # LC_SYMTAB, skipped
      & $put 16
      & $put 0; & $put 0
      & $put 0x1B     # LC_UUID
      & $put 24
      $bytes.AddRange($Uuid)
      return , $bytes.ToArray()
    }
    $uuidA = [byte[]](0..15)
    $uuidB = [byte[]](@(0xAB) * 16)
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-provenance-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    try {
      [System.IO.File]::WriteAllBytes((Join-Path $root "thin.dylib"), (& $newSlice $true 0x0100000C 0 $uuidA))
      [System.IO.File]::WriteAllBytes((Join-Path $root "thin32"), (& $newSlice $false 7 3 $uuidB))

      # Universal: big-endian fat header, two slices at 4096 and 8192.
      $x86 = & $newSlice $true 0x01000007 3 $uuidA
      $arm = & $newSlice $true 0x0100000C 2 $uuidB
      $fat = [byte[]]::new(8192 + $arm.Length)
      $putBig = { param([int]$Offset, [uint32]$Value) $raw = [System.BitConverter]::GetBytes($Value); [array]::Reverse($raw); [array]::Copy($raw, 0, $fat, $Offset, 4) }
      & $putBig 0 ([uint32]0xCAFEBABEL)
      & $putBig 4 2
      & $putBig 8 0x01000007; & $putBig 12 3; & $putBig 16 4096; & $putBig 20 $x86.Length; & $putBig 24 12
      & $putBig 28 0x0100000C; & $putBig 32 2; & $putBig 36 8192; & $putBig 40 $arm.Length; & $putBig 44 14
      [array]::Copy($x86, 0, $fat, 4096, $x86.Length)
      [array]::Copy($arm, 0, $fat, 8192, $arm.Length)
      [System.IO.File]::WriteAllBytes((Join-Path $root "universal"), $fat)

      # A Java class file starts with the same 0xCAFEBABE; its "count" is the class version.
      [System.IO.File]::WriteAllBytes((Join-Path $root "Main.class"), [byte[]](0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 0x37, 0, 0, 0, 0))
      New-GpTestElf -Path (Join-Path $root "elf64.so")

      $thin = Get-GpMachOUuids -Path (Join-Path $root "thin.dylib")
      Assert-GpEqual -Actual $thin.Count -Expected 1 -Message "A thin file has one UUID."
      Assert-GpEqual -Actual $thin[0].arch -Expected "arm64" -Message "The thin file's architecture should be named."
      Assert-GpEqual -Actual $thin[0].uuid -Expected "00010203-0405-0607-0809-0A0B0C0D0E0F" -Message "The UUID should be in dwarfdump's form."
      $thin32 = Get-GpMachOUuids -Path (Join-Path $root "thin32")
      Assert-GpEqual -Actual "$($thin32[0].arch) $($thin32[0].uuid)" -Expected "i386 ABABABAB-ABAB-ABAB-ABAB-ABABABABABAB" -Message "A 32-bit image should be read."

      $universal = Get-GpMachOUuids -Path (Join-Path $root "universal")
      Assert-GpEqual -Actual @($universal | ForEach-Object { "$($_.arch) $($_.uuid)" }) -Expected @(
        "x86_64 00010203-0405-0607-0809-0A0B0C0D0E0F",
        "arm64e ABABABAB-ABAB-ABAB-ABAB-ABABABABABAB"
      ) -Message "Each slice of a universal file should be listed in order."

      Assert-GpEqual -Actual (Get-GpMachOUuids -Path (Join-Path $root "Main.class")) -Expected $null -Message "A Java class file isn't Mach-O."
      Assert-GpEqual -Actual (Get-GpMachOUuids -Path (Join-Path $root "elf64.so")) -Expected $null -Message "An ELF file isn't Mach-O."

      # In the provenance file list, only Mach-O files get machoUuids.
      $files = @(Get-GpPayloadProvenanceFiles -PayloadRoot $root -LibraryPatterns @("*.dylib", "elf64.so", "universal"))
      $byName = @{}
      foreach ($file in $files) { $byName[$file.path] = $file }
      Assert-GpEqual -Actual @($byName["universal"].machoUuids).Count -Expected 2 -Message "A universal library should carry both UUIDs."
      Assert-GpEqual -Actual @($byName["thin.dylib"].machoUuids).Count -Expected 1 -Message "A thin library should carry its UUID as a one-item list."
      Assert-GpTrue -Condition (-not $byName["elf64.so"].PSObject.Properties["machoUuids"]) -Message "An ELF library should have no machoUuids key, so AppImage provenance is unchanged."
      $json = ConvertTo-Json @{ files = $files } -Depth 10 | ConvertFrom-Json
      $thinJson = @($json.files | Where-Object { $_.path -eq "thin.dylib" })[0]
      Assert-GpTrue -Condition ($thinJson.machoUuids -is [System.Array]) -Message "machoUuids should serialize as a JSON array even with one slice."
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "reads the CodeView PDB identity of PE32 and PE32+ files, and only the PDB's file name" {
    # A minimal PE: DOS header, PE signature, COFF header, optional header
    # with 16 data directories (debug = entry 6), one section holding the
    # debug directory and an RSDS record.
    $newPe = {
      param([bool]$Plus, [byte[]]$Guid, [uint32]$Age, [string]$PdbPath, [switch]$NoCodeView)
      $image = [byte[]]::new(0x400)
      $put16 = { param([int]$Offset, [int]$Value) [array]::Copy([System.BitConverter]::GetBytes([uint16]$Value), 0, $image, $Offset, 2) }
      $put32 = { param([int]$Offset, [long]$Value) [array]::Copy([System.BitConverter]::GetBytes([uint32]$Value), 0, $image, $Offset, 4) }
      & $put16 0 0x5A4D
      & $put32 0x3C 0x80
      & $put32 0x80 0x00004550
      $coff = 0x84
      $optionalSize = if ($Plus) { 240 } else { 224 }
      & $put16 ($coff + 2) 1
      & $put16 ($coff + 16) $optionalSize
      $optional = $coff + 20
      & $put16 $optional $(if ($Plus) { 0x20B } else { 0x10B })
      $directories = $optional + $(if ($Plus) { 112 } else { 96 })
      & $put32 ($directories - 4) 16
      & $put32 ($directories + 48) 0x1000
      & $put32 ($directories + 52) 28
      $section = $optional + $optionalSize
      & $put32 ($section + 8) 0x100
      & $put32 ($section + 12) 0x1000
      & $put32 ($section + 16) 0x200
      & $put32 ($section + 20) 0x200
      # Debug directory at file offset 0x200, the RSDS record at 0x240.
      & $put32 (0x200 + 12) $(if ($NoCodeView) { 4 } else { 2 })
      $nameBytes = [System.Text.Encoding]::UTF8.GetBytes($PdbPath + [char]0)
      & $put32 (0x200 + 16) (24 + $nameBytes.Length)
      & $put32 (0x200 + 24) 0x240
      & $put32 0x240 0x53445352
      [array]::Copy($Guid, 0, $image, 0x244, 16)
      & $put32 0x254 $Age
      [array]::Copy($nameBytes, 0, $image, 0x258, $nameBytes.Length)
      return , $image
    }
    $guidBytes = [byte[]](0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10)
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-provenance-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    try {
      [System.IO.File]::WriteAllBytes((Join-Path $root "libgnustep-base-1_31.dll"), (& $newPe $true $guidBytes 3 'D:\a\build\obj\libgnustep-base-1_31.pdb'))
      [System.IO.File]::WriteAllBytes((Join-Path $root "pe32.dll"), (& $newPe $false $guidBytes 10 "/home/builder/out/pe32.pdb"))
      [System.IO.File]::WriteAllBytes((Join-Path $root "nodebug.dll"), (& $newPe $true $guidBytes 1 "x.pdb" -NoCodeView))
      Set-Content -Path (Join-Path $root "text.dll") -Value "MZ but not a PE file"
      New-GpTestElf -Path (Join-Path $root "elf64.so")

      $plus = Get-GpPeCodeViewId -Path (Join-Path $root "libgnustep-base-1_31.dll")
      Assert-GpEqual -Actual $plus.guid -Expected "04030201-0605-0807-090A-0B0C0D0E0F10" -Message "The GUID should be read with its mixed-endian layout."
      Assert-GpEqual -Actual $plus.age -Expected 3 -Message "The age should be read."
      Assert-GpEqual -Actual $plus.pdb -Expected "libgnustep-base-1_31.pdb" -Message "Only the PDB's file name should be kept, not the build machine's directory."
      Assert-GpEqual -Actual $plus.symbolKey -Expected "0403020106050807090A0B0C0D0E0F103" -Message "The symbol-server key is the GUID's hex digits and the age in hex."
      $pe32 = Get-GpPeCodeViewId -Path (Join-Path $root "pe32.dll")
      Assert-GpEqual -Actual "$($pe32.pdb) $($pe32.symbolKey)" -Expected "pe32.pdb 0403020106050807090A0B0C0D0E0F10A" -Message "A PE32 file should be read too."
      foreach ($name in @("nodebug.dll", "text.dll", "elf64.so")) {
        Assert-GpEqual -Actual (Get-GpPeCodeViewId -Path (Join-Path $root $name)) -Expected $null -Message "$name has no CodeView record."
      }

      $files = @(Get-GpPayloadProvenanceFiles -PayloadRoot $root -LibraryPatterns @("*.dll", "elf64.so"))
      $byName = @{}
      foreach ($file in $files) { $byName[$file.path] = $file }
      Assert-GpEqual -Actual $byName["libgnustep-base-1_31.dll"].peCodeView.symbolKey -Expected $plus.symbolKey -Message "A DLL with CodeView should carry it in provenance."
      foreach ($name in @("nodebug.dll", "elf64.so")) {
        Assert-GpTrue -Condition (-not $byName[$name].PSObject.Properties["peCodeView"]) -Message "$name should have no peCodeView key."
      }
      $json = ConvertTo-Json @{ files = $files } -Depth 10
      Assert-GpTrue -Condition (-not $json.Contains("builder") -and -not $json.Contains("D:\\a")) -Message "No build machine path should reach the provenance JSON."
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "records the entry and the GNUstep libraries with paths relative to the payload" {
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-provenance-" + [guid]::NewGuid().ToString("N"))
    $libraryDirectory = Join-Path $root "usr/runtime/lib"
    $entryDirectory = Join-Path $root "usr/app/MyApp.app"
    New-Item -ItemType Directory -Force -Path $libraryDirectory, $entryDirectory | Out-Null
    try {
      New-GpTestElf -Path (Join-Path $libraryDirectory "libgnustep-base.so.1.31")
      New-GpTestElf -Path (Join-Path $libraryDirectory "libobjc.so.4.6")
      Set-Content -Path (Join-Path $libraryDirectory "libgnustep-base-1_31.dll") -Value "a Windows build of the same library"
      Set-Content -Path (Join-Path $libraryDirectory "libz.so.1") -Value "not a GNUstep library"
      New-Item -ItemType Directory -Force -Path (Join-Path $libraryDirectory "cmake/libobjc") | Out-Null
      Set-Content -Path (Join-Path $libraryDirectory "cmake/libobjc/libobjcConfig.cmake") -Value "not a shared library"
      Set-Content -Path (Join-Path $libraryDirectory "libobjc.a") -Value "a static archive"
      New-Item -ItemType Directory -Force -Path (Join-Path $libraryDirectory "libgnustep-back-032.bundle") | Out-Null
      New-GpTestElf -Path (Join-Path $libraryDirectory "libgnustep-back-032.bundle/libgnustep-back-032")
      New-GpTestElf -Path (Join-Path $entryDirectory "MyApp")
      if (-not $IsWindows) {
        New-Item -ItemType SymbolicLink -Path (Join-Path $libraryDirectory "libgnustep-base.so") -Target "libgnustep-base.so.1.31" | Out-Null
      }

      $files = @(Get-GpPayloadProvenanceFiles -PayloadRoot $root -LibraryPatterns @("libgnustep-*", "libobjc*") -EntryPath (Join-Path $entryDirectory "MyApp"))

      Assert-GpEqual -Actual @($files | ForEach-Object { "$($_.role):$($_.path)" }) -Expected @(
        "entry:usr/app/MyApp.app/MyApp",
        "library:usr/runtime/lib/libgnustep-back-032.bundle/libgnustep-back-032",
        "library:usr/runtime/lib/libgnustep-base-1_31.dll",
        "library:usr/runtime/lib/libgnustep-base.so.1.31",
        "library:usr/runtime/lib/libobjc.so.4.6"
      ) -Message "The entry and matching shared libraries should be listed once each, without symbolic links, other libraries, cmake files or static archives."
      Assert-GpEqual -Actual $files[3].elfBuildId -Expected $script:buildId -Message "An ELF library should carry its build ID."
      Assert-GpEqual -Actual $files[2].elfBuildId -Expected $null -Message "A non-ELF library has no build ID."
      Assert-GpEqual -Actual $files[3].sha256 -Expected (Get-GpFileSha256 -Path (Join-Path $libraryDirectory "libgnustep-base.so.1.31")) -Message "Each file should carry its SHA-256."
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "records a checkout's commit, and whether a tracked file changed" {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
      Set-ItResult -Skipped -Because "git is not available"
      return
    }

    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-provenance-git-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    try {
      & git -C $root init -q
      Set-Content -Path (Join-Path $root "one.txt") -Value "one"
      Set-Content -Path (Join-Path $root "two.txt") -Value "two"
      & git -C $root add one.txt two.txt
      & git -C $root -c user.name=test -c user.email=test@example.invalid commit -q -m fixture
      $commit = (& git -C $root rev-parse HEAD).Trim()

      $clean = Get-GpSourceRevision -Path $root
      Assert-GpEqual -Actual $clean["commit"] -Expected $commit -Message "The commit should be recorded."
      Assert-GpEqual -Actual $clean["dirty"] -Expected $false -Message "A clean checkout is not dirty."

      # One changed file: a single status line, which must still count.
      Add-Content -Path (Join-Path $root "one.txt") -Value "changed"
      Assert-GpEqual -Actual (Get-GpSourceRevision -Path $root)["dirty"] -Expected $true -Message "One changed tracked file makes the checkout dirty."

      Add-Content -Path (Join-Path $root "two.txt") -Value "changed"
      Assert-GpEqual -Actual (Get-GpSourceRevision -Path $root)["dirty"] -Expected $true -Message "Two changed tracked files make the checkout dirty."
      Assert-GpEqual -Actual (Get-GpSourceRevision -Path ([System.IO.Path]::GetTempPath())) -Expected $null -Message "Outside a checkout there's no revision."
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "checks a staged payload against the pinned toolchain's lock and build IDs" {
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-toolchain-pin-" + [guid]::NewGuid().ToString("N"))
    $stage = Join-Path $root "stage"
    $libraryDirectory = Join-Path $stage "runtime/System/Library/Libraries"
    New-Item -ItemType Directory -Force -Path $libraryDirectory | Out-Null
    try {
      New-GpTestElf -Path (Join-Path $libraryDirectory "libgnustep-base.so.1.31.1")
      $lockPath = Join-Path $root "gnustep-toolchain.lock.json"
      Set-Content -Path $lockPath -Value '{"schema_version":1,"kind":"custom-toolchain-lock","name":"fixture"}' -NoNewline
      $provenancePath = Join-Path $root "gnustep-toolchain-provenance.json"
      $writeProvenance = {
        param([string]$BuildId, [string]$LockSha256)
        [ordered]@{
          kind = "custom-gnustep-toolchain-provenance"
          schema_version = 1
          name = "fixture-toolchain"
          prefix = "/opt/private/build/prefix"
          lock = [ordered]@{ path = "/home/builder/gnustep-toolchain.lock.json"; sha256 = $LockSha256 }
          components = @([ordered]@{ name = "libs-base"; resolved_commit = "1111111111111111111111111111111111111111" })
          elf_files = [ordered]@{
            "System/Library/Libraries/libgnustep-base.so.1.31.1" = [ordered]@{ sha256 = ("0" * 64); build_id = $BuildId }
            "Tools/gdnc" = [ordered]@{ sha256 = ("1" * 64); build_id = $null }
          }
        } | ConvertTo-Json -Depth 8 | Set-Content -Path $provenancePath
      }
      $context = [pscustomobject]@{
        Manifest = @{
          toolchain = @{ provenanceFile = $provenancePath; lockFile = $lockPath }
          provenance = @{ libraries = @("libgnustep-*") }
        }
        ManifestRoot = $root
      }

      & $writeProvenance $script:buildId (Get-GpFileSha256 -Path $lockPath)
      $result = Test-GpToolchainPin -Context $context -PayloadRoot $stage
      Assert-GpEqual -Actual @($result.Issues).Count -Expected 0 -Message "A payload from the pinned toolchain should pass. Issues: $([string]::Join('; ', @($result.Issues)))"
      $summary = Get-GpToolchainProvenanceSummary -Context $context
      Assert-GpEqual -Actual $summary["name"] -Expected "fixture-toolchain" -Message "The release provenance should name the toolchain."
      Assert-GpEqual -Actual $summary["components"][0]["resolvedCommit"] -Expected "1111111111111111111111111111111111111111" -Message "The release provenance should carry the component commits."
      Assert-GpTrue -Condition (-not (($summary | ConvertTo-Json -Depth 6).Contains("/opt/private") -or ($summary | ConvertTo-Json -Depth 6).Contains("/home/builder"))) -Message "The release provenance should leave out the toolchain's paths."

      & $writeProvenance ("f" * 40) (Get-GpFileSha256 -Path $lockPath)
      $issues = [string]::Join("`n", @((Test-GpToolchainPin -Context $context -PayloadRoot $stage).Issues))
      Assert-GpTrue -Condition ($issues -match "runtime/System/Library/Libraries/libgnustep-base\.so\.1\.31\.1 has build ID $($script:buildId), which toolchain fixture-toolchain did not build \(the toolchain's libgnustep-base\.so\.1\.31\.1 has build ID $('f' * 40)\)") -Message "A library from another GNUstep should fail, naming it and both build IDs. Issues: $issues"

      $context.Manifest["toolchain"]["foreignLibraries"] = @("libgnustep-base.so*")
      $result = Test-GpToolchainPin -Context $context -PayloadRoot $stage
      Assert-GpEqual -Actual @($result.Issues).Count -Expected 0 -Message "A library listed in foreignLibraries should not fail. Issues: $([string]::Join('; ', @($result.Issues)))"
      Assert-GpTrue -Condition (@($result.Lines | Where-Object { $_ -like "FOREIGN *libgnustep-base.so.1.31.1 build ID $($script:buildId)*allowed by toolchain.foreignLibraries" }).Count -eq 1) -Message "A foreign library should still be reported. Lines: $([string]::Join('; ', @($result.Lines)))"
      $context.Manifest["toolchain"].Remove("foreignLibraries")

      # The same lock checked out with CRLF line endings still matches a
      # toolchain that hashed it with LF.
      $lfSha256 = Get-GpFileSha256 -Path $lockPath
      & $writeProvenance $script:buildId $lfSha256
      [System.IO.File]::WriteAllText($lockPath, "{`r`n  `"name`": `"fixture`"`r`n}`r`n")
      $crlfLock = (Get-GpToolchainLockSha256Candidates -Path $lockPath)
      [System.IO.File]::WriteAllText($lockPath, "{`n  `"name`": `"fixture`"`n}`n")
      Assert-GpEqual -Actual $crlfLock.Normalized -Expected (Get-GpFileSha256 -Path $lockPath) -Message "A CRLF lock normalizes to the LF lock's hash."
      & $writeProvenance $script:buildId (Get-GpFileSha256 -Path $lockPath)
      [System.IO.File]::WriteAllText($lockPath, "{`r`n  `"name`": `"fixture`"`r`n}`r`n")
      $issues = [string]::Join("`n", @((Test-GpToolchainPin -Context $context -PayloadRoot $stage).Issues))
      Assert-GpTrue -Condition (-not ($issues -match "different lock")) -Message "Only line endings differ, so the lock should match. Issues: $issues"
      Set-Content -Path $lockPath -Value '{"schema_version":1,"kind":"custom-toolchain-lock","name":"fixture"}' -NoNewline

      & $writeProvenance $script:buildId ("a" * 64)
      $issues = [string]::Join("`n", @((Test-GpToolchainPin -Context $context -PayloadRoot $stage).Issues))
      Assert-GpTrue -Condition ($issues -match "built from a different lock") -Message "A changed lock should fail. Issues: $issues"

      $context.Manifest["toolchain"]["provenanceFile"] = (Join-Path $root "missing.json")
      $issues = [string]::Join("`n", @((Test-GpToolchainPin -Context $context -PayloadRoot $stage).Issues))
      Assert-GpTrue -Condition ($issues -match "toolchain provenance file was not found") -Message "A missing provenance file should fail. Issues: $issues"

      $context.Manifest["toolchain"].Remove("provenanceFile")
      $issues = [string]::Join("`n", @((Test-GpToolchainPin -Context $context -PayloadRoot $stage).Issues))
      Assert-GpTrue -Condition ($issues -match "No toolchain provenance file is set") -Message "A toolchain section without a provenance file should say so. Issues: $issues"

      $context.Manifest.Remove("toolchain")
      Assert-GpEqual -Actual @((Test-GpToolchainPin -Context $context -PayloadRoot $stage).Issues).Count -Expected 0 -Message "Without a toolchain section nothing is checked."
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "fails shared validation for a payload built with a different GNUstep" {
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-toolchain-validate-" + [guid]::NewGuid().ToString("N"))
    $stage = Join-Path $root "stage"
    New-Item -ItemType Directory -Force -Path (Join-Path $stage "runtime/lib") | Out-Null
    $baseManifestPath = Join-Path $script:repoRoot "examples/sample-linux/package.manifest.json"
    $manifestPath = Join-Path (Split-Path -Parent $baseManifestPath) ("pester-toolchain-" + [guid]::NewGuid().ToString("N") + ".json")
    try {
      New-GpTestElf -Path (Join-Path $stage "runtime/lib/libobjc.so.4.6")
      $provenancePath = Join-Path $root "gnustep-toolchain-provenance.json"
      [ordered]@{
        kind = "custom-gnustep-toolchain-provenance"
        schema_version = 1
        name = "other-toolchain"
        lock = [ordered]@{ sha256 = ("0" * 64) }
        components = @()
        elf_files = [ordered]@{ "lib/libobjc.so.4.6" = [ordered]@{ sha256 = ("0" * 64); build_id = ("e" * 40) } }
      } | ConvertTo-Json -Depth 8 | Set-Content -Path $provenancePath

      $manifest = Get-GpJsonFile -Path $baseManifestPath
      $manifest["payload"]["stageRoot"] = $stage
      foreach ($key in @("root", "packageRoot", "logRoot", "tempRoot", "validationRoot")) {
        $manifest["outputs"][$key] = (Join-Path $root ("dist-" + $key))
      }
      $manifest["validation"]["smoke"]["requiredPaths"] = @()
      $manifest["validation"].Remove("packageContract")
      $manifest["toolchain"] = @{ provenanceFile = $provenancePath }
      $manifest | ConvertTo-Json -Depth 20 | Set-Content -Path $manifestPath -Encoding utf8

      $context = Get-GpManifestContext -Path $manifestPath
      $message = $null
      try {
        Invoke-GpSharedValidation -Context $context | Out-Null
      } catch {
        $message = $_.Exception.Message
      }
      Assert-GpTrue -Condition ($null -ne $message) -Message "Shared validation should fail for a library the pinned toolchain didn't build."
      $log = Get-Content -Raw -Path (Get-ChildItem -Path (Join-Path $root "dist-logRoot") -Recurse -Filter *.log | Select-Object -First 1).FullName
      Assert-GpTrue -Condition ($log -match "\[toolchain\]" -and $log -match "runtime/lib/libobjc\.so\.4\.6 has build ID") -Message "The validation log should name the library. Log: $log"
    } finally {
      Remove-Item -Force -ErrorAction SilentlyContinue $manifestPath
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "refuses a file outside the payload rather than publish its path" {
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-provenance-outside-" + [guid]::NewGuid().ToString("N"))
    $payload = Join-Path $root "payload"
    New-Item -ItemType Directory -Force -Path $payload | Out-Null
    try {
      $outside = Join-Path $root "MyApp"
      New-GpTestElf -Path $outside
      $failure = $null
      try {
        Get-GpPayloadProvenanceFiles -PayloadRoot $payload -EntryPath $outside | Out-Null
      } catch {
        $failure = $_.Exception.Message
      }
      Assert-GpTrue -Condition ($failure -like "*is not inside the payload root*") -Message "An entry outside the payload should stop provenance. Got: $failure"
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "hashes the artifact and the other files the build publishes" {
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("gp-provenance-doc-" + [guid]::NewGuid().ToString("N"))
    $payload = Join-Path $root "payload"
    New-Item -ItemType Directory -Force -Path $payload | Out-Null
    try {
      $artifactPath = Join-Path $root "MyApp-1.0.0-win64.msi"
      $zipPath = Join-Path $root "MyApp-1.0.0-win64-portable.zip"
      Set-Content -Path $artifactPath -Value "msi"
      Set-Content -Path $zipPath -Value "zip"
      $manifest = Get-GpDefaultManifest
      $manifest["package"] = @{ id = "com.example.myapp"; name = "MyApp"; version = "1.0.0" }
      $context = [pscustomobject]@{ Manifest = $manifest; ManifestRoot = $root; ToolRoot = $root }

      $path = Write-GpProvenanceDocument -Context $context -Backend "msi" -ArtifactPath $artifactPath -PayloadRoot $payload -RelatedArtifactPaths @($zipPath, (Join-Path $root "missing.zip"))
      $document = Get-Content -Raw -Path $path | ConvertFrom-Json
      Assert-GpEqual -Actual @($document.relatedArtifacts).Count -Expected 1 -Message "Only related files that exist should be listed."
      Assert-GpEqual -Actual $document.relatedArtifacts[0].name -Expected "MyApp-1.0.0-win64-portable.zip" -Message "The portable ZIP should be named."
      Assert-GpEqual -Actual $document.relatedArtifacts[0].sha256 -Expected (Get-GpFileSha256 -Path $zipPath) -Message "The portable ZIP should be hashed."

      $path = Write-GpProvenanceDocument -Context $context -Backend "appimage" -ArtifactPath $artifactPath -PayloadRoot $payload
      Assert-GpEqual -Actual @((Get-Content -Raw -Path $path | ConvertFrom-Json).relatedArtifacts).Count -Expected 0 -Message "Without related files the list is empty."

      # The reusable workflow's toolchain root, when there is one, is recorded.
      $toolchainRoot = Join-Path $root "gnustep-cli-new"
      New-Item -ItemType Directory -Force -Path (Join-Path $toolchainRoot "clang64/include/GNUstepBase") | Out-Null
      Set-Content -Path (Join-Path $toolchainRoot "clang64/include/GNUstepBase/GSConfig.h") -Value "#define GNUSTEP_BASE_VERSION 1.31.1"
      $previousRoot = $env:GP_GNUSTEP_CLI_ROOT
      try {
        $env:GP_GNUSTEP_CLI_ROOT = $toolchainRoot
        $document = Get-Content -Raw -Path (Write-GpProvenanceDocument -Context $context -Backend "msi" -ArtifactPath $artifactPath -PayloadRoot $payload) | ConvertFrom-Json
        Assert-GpEqual -Actual $document.gnustepVersions.base -Expected "1.31.1" -Message "The toolchain's gnustep-base version should be recorded."
        Assert-GpEqual -Actual $document.gnustepVersions.headers -Expected "clang64/include" -Message "Only the root-relative header path should be recorded."
        $env:GP_GNUSTEP_CLI_ROOT = ""
        $document = Get-Content -Raw -Path (Write-GpProvenanceDocument -Context $context -Backend "msi" -ArtifactPath $artifactPath -PayloadRoot $payload) | ConvertFrom-Json
        Assert-GpEqual -Actual $document.gnustepVersions -Expected $null -Message "Without a toolchain root there's nothing to record."
      } finally {
        $env:GP_GNUSTEP_CLI_ROOT = $previousRoot
      }
    } finally {
      Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
    }
  }

  It "lists the GNUstep runtime libraries by default and can be turned off" {
    $manifest = Get-GpDefaultManifest
    $settings = Get-GpProvenanceSettings -Context ([pscustomobject]@{ Manifest = $manifest })
    Assert-GpTrue -Condition $settings.Enabled -Message "Provenance should be on by default."
    foreach ($name in @("libgnustep-base.so.1.31", "libgnustep-gui-0_32.dll", "libobjc.so.4.6", "libdispatch.so", "dispatch.dll", "libBlocksRuntime.so")) {
      Assert-GpTrue -Condition (@($settings.Libraries | Where-Object { $name -like $_ }).Count -gt 0) -Message "$name should be recorded by default."
    }

    $manifest["provenance"]["enabled"] = $false
    $settings = Get-GpProvenanceSettings -Context ([pscustomobject]@{ Manifest = $manifest })
    Assert-GpTrue -Condition (-not $settings.Enabled) -Message "provenance.enabled = false should turn it off."
  }
}

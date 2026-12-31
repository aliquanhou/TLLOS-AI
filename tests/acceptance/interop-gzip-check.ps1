$ErrorActionPreference = 'Stop'
$repo = 'F:\TLLOS-AI-study'
$env:PATH = "$repo\toolchain\mingw64\bin;C:\Program Files\Git\cmd;C:\Windows\System32;C:\Windows"
$work = Join-Path $env:TEMP ('gzipinterop-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
New-Item -ItemType Directory -Path $work -Force | Out-Null

$text = ("interop test: tllos gzip must be readable by a standard inflater. " * 12)

# a program that writes our gzip bytes as hex, then reads back a file we hand it
$prog = @'
from "../../stdlib/gzip" import gzip_compress, gzip_decompressText

fn main() {
    let args = process.argv
    let mode = convert.toString(args[2])
    if mode == "emit" {
        let text = "interop test: tllos gzip must be readable by a standard inflater. interop test: tllos gzip must be readable by a standard inflater. interop test: tllos gzip must be readable by a standard inflater. interop test: tllos gzip must be readable by a standard inflater. interop test: tllos gzip must be readable by a standard inflater. interop test: tllos gzip must be readable by a standard inflater. interop test: tllos gzip must be readable by a standard inflater. interop test: tllos gzip must be readable by a standard inflater. interop test: tllos gzip must be readable by a standard inflater. interop test: tllos gzip must be readable by a standard inflater. interop test: tllos gzip must be readable by a standard inflater. interop test: tllos gzip must be readable by a standard inflater. "
        io.println(bytes.toHex(gzip_compress(text)))
    }
    if mode == "read" {
        let hex = fs.readFile(convert.toString(args[3]))
        let raw = bytes.fromHex(strings.trim(hex))
        io.println(gzip_decompressText(raw))
    }
}
'@
$progPath = Join-Path $repo 'tests\acceptance\interop_gzip_tmp.tll'
[IO.File]::WriteAllText($progPath, $prog, (New-Object System.Text.UTF8Encoding($false)))
$bin = Join-Path $work 'interop.tllbc'

& "$repo\host\c\tllvm.exe" "$repo\tools\TLLC\tllc.tllbc" compile $progPath -o $bin 2>&1 | Select-Object -Last 2

$ourHex = (& "$repo\host\c\tllvm.exe" $bin emit) -join ''
$ourBytes = [byte[]]::new($ourHex.Length / 2)
for ($i = 0; $i -lt $ourBytes.Length; $i++) { $ourBytes[$i] = [Convert]::ToByte($ourHex.Substring($i * 2, 2), 16) }
"our stream: $($ourBytes.Length) bytes for $($text.Length) bytes of text"

# 1. a standard inflater must read our stream
$ms = [IO.MemoryStream]::new($ourBytes)
$gz = [IO.Compression.GZipStream]::new($ms, [IO.Compression.CompressionMode]::Decompress)
$sr = [IO.StreamReader]::new($gz, [Text.Encoding]::UTF8)
$decoded = $sr.ReadToEnd(); $sr.Dispose(); $gz.Dispose(); $ms.Dispose()
if ($decoded -ceq $text) { 'PASS: .NET GZipStream decodes our stream byte-for-byte' } else { "FAIL: got '$($decoded.Substring(0, 20))'" }

# 2. our decoder must read a stored-block stream produced by .NET (NoCompression)
$out = [IO.MemoryStream]::new()
$gz2 = [IO.Compression.GZipStream]::new($out, [IO.Compression.CompressionLevel]::NoCompression, $false)
$buf = [Text.Encoding]::UTF8.GetBytes($text)
$gz2.Write($buf, 0, $buf.Length); $gz2.Dispose()
$storedHex = [BitConverter]::ToString($out.ToArray()) -replace '-', ''
$storedPath = Join-Path $work 'stored.hex'
[IO.File]::WriteAllText($storedPath, $storedHex)
$fromOurReader = (& "$repo\host\c\tllvm.exe" $bin read $storedPath) -join "`n"
if ($fromOurReader.TrimEnd("`n") -ceq $text) { 'PASS: our decoder reads a stored-block stream from .NET' } else { 'FAIL: stored-block decode differed' }

# 3. a dynamic-Huffman stream from .NET must be refused loudly, not mis-decoded
$out2 = [IO.MemoryStream]::new()
$gz3 = [IO.Compression.GZipStream]::new($out2, [IO.Compression.CompressionLevel]::Optimal, $false)
$gz3.Write($buf, 0, $buf.Length); $gz3.Dispose()
$dynHex = [BitConverter]::ToString($out2.ToArray()) -replace '-', ''
$dynPath = Join-Path $work 'dynamic.hex'
[IO.File]::WriteAllText($dynPath, $dynHex)
$dynOut = (& "$repo\host\c\tllvm.exe" $bin read $dynPath 2>&1) -join "`n"
$dynCode = $LASTEXITCODE
if ($dynCode -ne 0 -and $dynOut -match 'dynamic Huffman blocks') {
    'PASS: dynamic-Huffman stream refused with a clear message (not mis-decoded)'
} else {
    "FAIL: dynamic stream should be refused; exit=$dynCode out=$dynOut"
}

Remove-Item -LiteralPath $progPath -Force
Remove-Item -LiteralPath $work -Recurse -Force

# Requires .NET 10 SDK; run from any directory.
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    dotnet build src/BlueCat.Sdk/BlueCat.Sdk.csproj -c Release
    if ($LASTEXITCODE -ne 0) { throw 'SDK build failed.' }
    dotnet run --project tests/BlueCat.Sdk.Tests/BlueCat.Sdk.Tests.csproj -c Release
    if ($LASTEXITCODE -ne 0) { throw 'Offline checks failed.' }
    dotnet pack src/BlueCat.Sdk/BlueCat.Sdk.csproj -c Release --no-build -o artifacts
    if ($LASTEXITCODE -ne 0) { throw 'Package failed.' }
} finally {
    Pop-Location
}

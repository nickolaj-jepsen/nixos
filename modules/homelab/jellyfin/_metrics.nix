# Build against the server's own assemblies, not a second set from NuGet.
{
  pkgs,
  jellyfin,
  serverAbi,
}: let
  name = "Playback Metrics";
  version = "1.1.0.0";
  targetAbi = serverAbi;
in
  pkgs.runCommand "jellyfin-playback-metrics" {
    nativeBuildInputs = [pkgs.dotnetCorePackages.sdk_10_0];
  } ''
    export HOME=$TMPDIR DOTNET_CLI_TELEMETRY_OPTOUT=1
    cp ${./JellyfinMetrics.cs} JellyfinMetrics.cs
    cat > JellyfinMetrics.csproj <<'EOF'
    <Project Sdk="Microsoft.NET.Sdk">
      <PropertyGroup>
        <TargetFramework>net10.0</TargetFramework>
        <AssemblyVersion>${version}</AssemblyVersion>
        <RestoreSources>$(MSBuildProjectDirectory)</RestoreSources>
      </PropertyGroup>
      <ItemGroup>
        <FrameworkReference Include="Microsoft.AspNetCore.App" />
        <Reference Include="${jellyfin}/lib/jellyfin/MediaBrowser.*.dll" />
        <Reference Include="${jellyfin}/lib/jellyfin/Prometheus.NetStandard.dll" />
      </ItemGroup>
    </Project>
    EOF
    dotnet build -c Release --nologo
    install -Dm644 bin/Release/net10.0/JellyfinMetrics.dll "$out/JellyfinMetrics.dll"
    echo '${builtins.toJSON {
      inherit name version targetAbi;
      guid = "5051fae2-d949-43f7-baa6-46d50470bead";
      status = "Active";
      autoUpdate = false;
    }}' > "$out/meta.json"
  ''

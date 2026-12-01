{ pkgs, lib, config, ... }:

{
  # .NET 8 SDK, matching PhoenixDotNet.csproj (net8.0).
  # devenv 2.1's languages.dotnet module defaults to sdk_8_0 and sets
  # DOTNET_ROOT plus an ICU library path. It has no version option.
  languages.dotnet.enable = true;

  packages = [
    pkgs.git
    pkgs.unixodbc
    pkgs.curl
  ];

  env = {
    ASPNETCORE_ENVIRONMENT = "Development";
    DOTNET_CLI_TELEMETRY_OPTOUT = "1";
    DOTNET_NOLOGO = "1";
    DOTNET_SKIP_FIRST_TIME_EXPERIENCE = "1";
    DOTNET_WATCH_SUPPRESS_LAUNCH_BROWSER = "1";
  };

  # Restore before the shell and before the API process. Skipped when
  # PhoenixDotNet.csproj has not changed since the last successful run.
  tasks."phoenix:restore" = {
    exec = "dotnet restore PhoenixDotNet.csproj";
    execIfModified = [ "PhoenixDotNet.csproj" ];
    before = [
      "devenv:enterShell"
      "devenv:processes:api"
    ];
  };

  tasks."phoenix:build" = {
    exec = "dotnet build PhoenixDotNet.csproj --nologo";
    after = [ "phoenix:restore" ];
    before = [ "devenv:enterTest" ];
  };

  # Program.cs binds these ports itself, so they stay fixed.
  # Phoenix connection retries run in the background, so Kestrel listens
  # as soon as the build finishes.
  processes.api = {
    exec = ''
      export LD_LIBRARY_PATH="${lib.makeLibraryPath [ pkgs.unixodbc ]}:$LD_LIBRARY_PATH"
      exec dotnet watch --project PhoenixDotNet.csproj run --non-interactive
    '';
    ready = {
      http.get = {
        port = 8099;
        path = "/api/phoenix/health";
      };
      initial_delay = 2;
      period = 2;
      probe_timeout = 3;
      failure_threshold = 15;
      timeout = 120;
    };
  };

  enterShell = ''
    export LD_LIBRARY_PATH="${lib.makeLibraryPath [ pkgs.unixodbc ]}:''${LD_LIBRARY_PATH:-}"
    echo "Phoenix .NET API (devenv)"
    echo "  devenv up                              API on :8099, SQL GUI on :8100"
    echo "  devenv tasks run phoenix:build         compile"
    echo "  docker compose up -d opdb-docker       Phoenix Query Server on :8765 (optional)"
    dotnet --version
  '';

  enterTest = ''
    echo "phoenix:build completed"
  '';
}

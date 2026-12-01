{ pkgs, lib, ... }:

let
  # This nixpkgs pin has no pkgs.solr. Solr 10.1.0 is the current stable
  # release and requires Java 21. The distribution is a shell script plus
  # jars, so the wrapper only has to put Java and the tools bin/solr calls
  # (ps, lsof, grep) on PATH.
  solr = pkgs.stdenv.mkDerivation (finalAttrs: {
    pname = "solr";
    version = "10.1.0";

    src = pkgs.fetchurl {
      url = "https://archive.apache.org/dist/solr/solr/${finalAttrs.version}/solr-${finalAttrs.version}.tgz";
      sha256 = "0f0wczwhdyvd0jqq5j50d009ndblvs5zicc25shnrkpv0hs31hk7";
    };

    nativeBuildInputs = [ pkgs.makeWrapper ];
    dontConfigure = true;
    dontBuild = true;
    dontStrip = true;

    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      cp -a . "$out/"
      # Nix bash is built without the compgen builtin. Solr uses it once,
      # to export SOLR_* (and similar) names into the JVM environment.
      substituteInPlace "$out/bin/solr" \
        --replace-fail 'for var in $(compgen -v); do' \
        'for var in $(set | sed -n "s/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p"); do'
      wrapProgram "$out/bin/solr" \
        --set JAVA_HOME ${pkgs.jdk21} \
        --prefix PATH : ${lib.makeBinPath [
          pkgs.jdk21
          pkgs.lsof
          pkgs.procps
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.gawk
          pkgs.gnused
          pkgs.findutils
        ]}
      runHook postInstall
    '';

    meta.mainProgram = "solr";
  });
in
{
  # .NET 8 SDK, matching PhoenixDotNet.csproj (net8.0).
  # devenv 2.1's languages.dotnet module defaults to sdk_8_0 and sets
  # DOTNET_ROOT plus an ICU library path. It has no version option.
  languages.dotnet.enable = true;

  packages = [
    pkgs.git
    pkgs.unixodbc
    pkgs.curl
    solr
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

  # Solr 10 starts a SolrCloud node with embedded ZooKeeper unless asked
  # for user-managed mode. This is one standalone node. --foreground keeps
  # the JVM as the supervised process. Home, logs, and pid files must live
  # under DEVENV_STATE: the install tree is in the Nix store and read-only.
  # Bind stays on 127.0.0.1, which is Solr's own default.
  processes.solr = {
    exec = ''
      export SOLR_INCLUDE="${solr}/bin/solr.in.sh"
      export SOLR_HOME="$DEVENV_STATE/solr/home"
      export SOLR_LOGS_DIR="$DEVENV_STATE/solr/logs"
      export SOLR_PID_DIR="$DEVENV_STATE/solr"
      export SOLR_HOST_BIND="127.0.0.1"
      export SOLR_HEAP="512m"
      export SOLR_ULIMIT_CHECKS="false"
      mkdir -p "$SOLR_HOME" "$SOLR_LOGS_DIR" "$SOLR_PID_DIR"
      exec ${solr}/bin/solr start --foreground --user-managed --port 8983 --solr-home "$SOLR_HOME"
    '';
    ready = {
      http.get = {
        port = 8983;
        path = "/solr/admin/info/system";
      };
      initial_delay = 5;
      period = 2;
      probe_timeout = 3;
      failure_threshold = 40;
      timeout = 180;
    };
  };

  enterShell = ''
    export LD_LIBRARY_PATH="${lib.makeLibraryPath [ pkgs.unixodbc ]}:''${LD_LIBRARY_PATH:-}"
    echo "Phoenix .NET API (devenv)"
    echo "  devenv up                              API on :8099, SQL GUI on :8100, Solr on :8983"
    echo "  Solr admin                             http://127.0.0.1:8983/solr/"
    echo "  devenv tasks run phoenix:build         compile"
    echo "  docker compose up -d opdb-docker       Phoenix Query Server on :8765 (optional)"
    dotnet --version
  '';

  enterTest = ''
    echo "phoenix:build completed"
  '';
}

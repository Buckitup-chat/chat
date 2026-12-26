[
  import_deps: [:phoenix, :rewire],
  subdirectories: ["apps/*"],
  plugins: [Phoenix.LiveView.HTMLFormatter],
  inputs: ["*.{heex,ex,exs}", "{config,credo_checks,lib,test}/**/*.{heex,ex,exs}"]
]

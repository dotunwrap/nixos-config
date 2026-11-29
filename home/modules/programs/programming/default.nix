_:
{
  lib,
  ...
}:

with lib;

{
  options.programs.programming = {
    c.enable = mkEnableOption "Enable C";
    cpp.enable = mkEnableOption "Enable C++";
    go.enable = mkEnableOption "Enable Go";
    javascript.enable = mkEnableOption "Enable JavaScript";
    python.enable = mkEnableOption "Enable Python";
    rust.enable = mkEnableOption "Enable Rust";
    typst.enable = mkEnableOption "Enable Typst";
    zig.enable = mkEnableOption "Enable Zig";
  };
}

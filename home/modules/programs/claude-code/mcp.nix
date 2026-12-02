{ pkgs }:
{
  deepwiki = {
    type = "http";
    url = "https://mcp.deepwiki.com/mcp";
  };

  # neka-nat/freecad-mcp: talks to the RPC server of the FreeCADMCP addon (programs.freecad installs
  # it; start it from FreeCAD's "MCP Addon" toolbar). Run with uvx against Nix's Python, since uv's
  # own downloaded interpreters cannot run on NixOS. Pinned: bump only after review.
  freecad = {
    type = "stdio";
    command = "${pkgs.uv}/bin/uvx";
    args = [ "freecad-mcp==0.1.33" ];
    env = {
      UV_PYTHON_DOWNLOADS = "never";
      UV_PYTHON = "${pkgs.python3}/bin/python3";
    };
  };
}

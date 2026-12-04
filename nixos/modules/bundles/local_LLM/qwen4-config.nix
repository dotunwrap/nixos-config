{ lib, pkgs }:
# What the converters' `--model` needs of Qwen/Qwen4-35B-A3B: the configuration, the processor
# files and the tokenizer-compat folder (revision 849378c8), not the safetensors.
pkgs.linkFarm "qwen4-35b-a3b-config" (
  map
    (f: {
      inherit (f) name;
      path = pkgs.fetchurl {
        url = "https://huggingface.co/Qwen/Qwen4-35B-A3B/resolve/849378c8/${f.name}";
        name = lib.replaceStrings [ "/" ] [ "-" ] f.name;
        inherit (f) hash;
      };
    })
    [
      {
        name = "config.json";
        hash = "sha256-FPGnQw0a9kHFRa1Uv/PAVBmU3FqAYc1YJF/29ISgsbo=";
      }
      {
        name = "configuration.json";
        hash = "sha256-j6IJ7xisU96gxHz41vTpLJB1ZaSXG+5BPBdy4xSiUfo=";
      }
      {
        name = "generation_config.json";
        hash = "sha256-/XrtpLHFwjyAOBqzKga95modqaAmajrnXv9zlcg6Cfw=";
      }
      {
        name = "preprocessor_config.json";
        hash = "sha256-h/Ic9bwsVNOTKub5waenuuT6CPYip4uSJC/ykfGqrTs=";
      }
      {
        name = "processor_config.json";
        hash = "sha256-fZp4NP5vGxUQFC+ZAC1RzvFlR2GXaSVkLwiZe03Cdq8=";
      }
      {
        name = "tokenizer_config.json";
        hash = "sha256-kFykENeS5qw1DIswR/SepRq16aLoPwVCJqaM9FgRLRU=";
      }
      {
        name = "video_preprocessor_config.json";
        hash = "sha256-yE6cXnnT0Ft83Rk2KgPZtBzBzBr0xBt92r45nBYoqFo=";
      }
      {
        name = "tiktoken.model";
        hash = "sha256-CWKnBeMbvkoifv0oAXJArZc3ilrrFuoPoLgYBI3acxU=";
      }
      {
        name = "tokenizer-compat/chat_template.jinja";
        hash = "sha256-M9j+HLxJszIK9K/lSwC5yxTb8mdF4ihPpgG79G65WOA=";
      }
      {
        name = "tokenizer-compat/merges.txt";
        hash = "sha256-yBbY93BTz1LE4/fsoTBGCz9sxywerDG7AlHbOKhqdd0=";
      }
      {
        name = "tokenizer-compat/tokenizer.json";
        hash = "sha256-rPuLXxrv5bZwXLM/S9guBSXvzWwmZY8moVOXaWmDJi4=";
      }
      {
        name = "tokenizer-compat/tokenizer_config.json";
        hash = "sha256-MW7KgHW+3bB6ezE1feJS0KIIueVQ1E7HI0WeRsja/ak=";
      }
      {
        name = "tokenizer-compat/vocab.json";
        hash = "sha256-rwCqgK8cdZa4E/b0Ej/8cHka6vz5A/ZtxVBs+Nk7e0I=";
      }
    ]
)

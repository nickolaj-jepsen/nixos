# The design system's highlighting as a VS Code theme. The scopes are those of its Shiki theme,
# packages/design/src/shiki.ts in fireproof-design. The workbench colors are in theme.nix.
{
  lib,
  vscode-utils,
  writeTextFile,
  runCommand,
  syntax,
}: let
  name = "fireproof-syntax";
  rule = color: scope: {
    inherit scope;
    settings.foreground = "#${syntax.${color}}";
  };

  theme = {
    name = "Fireproof";
    type = "dark";
    colors."editor.foreground" = "#${syntax.text}";
    tokenColors = [
      (rule "comment" ["comment" "punctuation.definition.comment"])
      (rule "punctuation" ["keyword.operator" "punctuation" "meta.brace"])
      (rule "keyword" ["keyword" "keyword.control" "storage" "storage.type" "variable.language"])
      (rule "string" ["string" "string.quoted" "punctuation.definition.string" "markup.inline.raw"])
      (rule "number" ["constant.numeric" "constant.language" "constant.character" "support.constant"])
      (rule "function" [
        "entity.name.function"
        "support.function"
        "meta.function-call entity.name.function"
        "entity.name.command"
        "support.function.builtin.shell"
      ])
      (rule "type" [
        "entity.name.type"
        "entity.name.class"
        "entity.other.inherited-class"
        "support.type"
        "support.class"
      ])
      (rule "variable" [
        "support.type.property-name"
        "meta.object-literal.key"
        "variable.other.property"
        "variable.css"
      ])
      (rule "tag" ["entity.name.tag" "entity.other.attribute-name" "variable.parameter"])
      (lib.recursiveUpdate (rule "text" ["markup.heading" "markup.bold"]) {settings.fontStyle = "bold";})
      {
        scope = ["markup.italic"];
        settings.fontStyle = "italic";
      }
      (rule "invalid" ["markup.deleted" "invalid"])
      (rule "keyword" ["markup.inserted"])
    ];
  };

  manifest = {
    inherit name;
    publisher = "fireproof";
    version = "1.0.0";
    engines.vscode = "^1.12.0";
    categories = ["Themes"];
    contributes.themes = [
      {
        label = theme.name;
        uiTheme = "vs-dark";
        path = "./theme.json";
      }
    ];
  };

  json = file: value:
    writeTextFile {
      name = file;
      text = builtins.toJSON value;
    };
in
  vscode-utils.buildVscodeExtension {
    pname = name;
    inherit (manifest) version;
    vscodeExtPublisher = manifest.publisher;
    vscodeExtName = name;
    vscodeExtUniqueId = "${manifest.publisher}.${name}";
    src = runCommand "extension" {} ''
      mkdir $out
      cp ${json "package.json" manifest} $out/package.json
      cp ${json "theme.json" theme} $out/theme.json
    '';
  }

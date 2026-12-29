# Run with `nix-unit contrib/nixpkgs-bridge/tests.nix`
{
  pkgs ? import (import ../../npins).nixpkgs { },
}:
let
  inherit (pkgs) lib;
  inherit (import ../..) adios adios-contrib;
  t = adios.types;
  bridge = import ./. { inherit lib adios; };

  # Merge `defs` as definitions of one option of an adios type
  evalOption =
    option: defs:
    (lib.evalModules {
      modules = [
        (bridge.toNixpkgs {
          module.options.x = option;
          module.impl = _: { };
          at = [ "m" ];
          config = _: { };
        })
      ]
      ++ map (x: { m = { inherit x; }; }) defs;
    }).config.m.x;
  eval = type: evalOption { inherit type; };

  packagesOption.options.packages = lib.mkOption {
    type = lib.types.listOf lib.types.package;
    default = [ ];
  };
  inputs = { pkgs, ... }: { nixpkgs = { inherit pkgs; }; };
  evalModule =
    module: at: config: modules:
    (lib.evalModules {
      specialArgs = { inherit pkgs; };
      modules = [
        packagesOption
        (bridge.toNixpkgs { inherit module at inputs config; })
      ]
      ++ modules;
    });

  hello = evalModule (import ../../doc/src/examples/hello.nix) [ "programs" "hello" ] (r: {
    packages = r.packages or [ ];
  });
  names = e: map (p: p.pname) e.config.packages;

  treefmt = evalModule (import ../modules/treefmt adios) [ "treefmt" ] (r: { packages = [ r ]; });
  formatter = name: {
    inherit name;
    treefmt = {
      command = "x";
      includes = [ "*" ];
    };
  };

  s = t.struct "s" {
    a = t.int;
    tags = t.optionalAttr (t.listOf t.string);
  };
  strict = s.override { unknown = false; };
  throws = expr: {
    inherit expr;
    expectedError.type = "ThrownError";
  };
in
{
  types = {
    testListMerge = {
      expr = lib.sort lib.lessThan (eval (t.listOf t.string) [ [ "a" ] [ "b" ] ]);
      expected = [ "a" "b" ];
    };
    testListElementInvalid = throws (eval (t.listOf t.string) [ [ 1 ] ]);
    testStringConflict = throws (eval t.string [ "a" "b" ]);
    testStructMerge = {
      expr = eval s [ { a = 1; } { tags = [ "x" ]; } ];
      expected = { a = 1; tags = [ "x" ]; };
    };
    testStructOmitsUnset = {
      expr = eval s [ { a = 1; } ];
      expected.a = 1;
    };
    testStructMissingMember = throws (builtins.deepSeq (eval s [ { tags = [ ]; } ]) null);
    testStructUnknownAllowed = {
      expr = eval s [ { a = 1; b = 2; } ];
      expected = { a = 1; b = 2; };
    };
    testStructUnknownRejected = throws (builtins.deepSeq (eval strict [ { a = 1; b = 2; } ]) null);
    testStructInvariant = throws (
      eval (s.override { verify = v: if v.a > 1 then "too large" else null; }) [ { a = 2; } ]
    );
    testNestedInvariant = throws (
      eval (t.listOf (s.override { verify = v: if v.a > 1 then "too large" else null; })) [ [ { a = 2; } ] ]
    );
    testStructMemberPriority = {
      expr = eval (t.attrsOf s) [ { k.a = 1; } { k.a = lib.mkForce 2; } ];
      expected.k.a = 2;
    };
    testStructNotTotal = {
      expr = eval ((t.struct "p" { a = t.int; }).override { total = false; }) [ { } ];
      expected = { };
    };
    testUnionPicksFullMatch = {
      expr = eval (t.union [ (t.listOf t.int) (t.listOf t.string) ]) [ [ "a" ] ];
      expected = [ "a" ];
    };
    testUnionInvalid = throws (eval (t.union [ t.int t.string ]) [ true ]);
    testNullable = {
      expr = eval (t.option t.int) [ null ];
      expected = null;
    };
    testEnumInvalid = throws (eval (t.enum "e" [ "a" ]) [ "b" ]);
    testTupleNotConcatenated = throws (eval (t.tuple [ t.int ]) [ [ 1 ] [ 2 ] ]);
    # The name must not affect the conversion
    testCustomNamedLikeBuiltin = {
      expr = eval (t.typedef "string" builtins.isInt) [ 1 ];
      expected = 1;
    };
    testRecursive = {
      expr =
        let
          tree = t.attrsOf (t.rename "node" (t.union [ t.string tree ]));
        in
        eval tree [ { a.b.c = "x"; } { a.b.d = "y"; } ];
      expected.a.b = { c = "x"; d = "y"; };
    };
    testCustomMerge = {
      expr = evalOption {
        type = t.string;
        merge = vs: lib.concatStringsSep "," (lib.sort lib.lessThan vs);
      } [ "a" "b" ];
      expected = "a,b";
    };
    testCustomMergeVerified = throws (evalOption { type = t.string; merge = _: 1; } [ "a" ]);
  };

  hello = {
    testDisabled = {
      expr = names (hello [ ]);
      expected = [ ];
    };
    testEnabled = {
      expr = names (hello [ { programs.hello.enable = true; } ]);
      expected = [ "hello" ];
    };
    testMkForce = {
      expr = names (hello [ { programs.hello.enable = true; } { programs.hello.enable = lib.mkForce false; } ]);
      expected = [ ];
    };
    testMkDefault = {
      expr = names (hello [ { programs.hello.enable = lib.mkDefault true; } ]);
      expected = [ "hello" ];
    };
    testComputedDefault = {
      expr = (hello [ ]).config.programs.hello.package.pname;
      expected = "hello";
    };
    testDefaultTextIsStatic = {
      expr = (hello [ ]).options.programs.hello.package.defaultText.text;
      expected = "computed from other options";
    };
  };

  treefmt = {
    testSameDerivation =
      let
        options = {
          projectRootFile = "flake.nix";
          formatters = [ (formatter "a") ];
        };
      in
      {
        expr = (lib.head (treefmt [ { treefmt = options; } ]).config.packages).drvPath;
        expected =
          ((adios adios-contrib {
            options = {
              "/nixpkgs" = { inherit pkgs; };
              "/treefmt" = options;
            };
          }).modules.treefmt { }).drvPath;
      };
    testFormattersMerge = {
      expr = lib.sort lib.lessThan (
        map (f: f.name)
          (treefmt [
            { treefmt.formatters = [ (formatter "a") ]; }
            { treefmt.formatters = [ (formatter "b") ]; }
          ]).config.treefmt.formatters
      );
      expected = [ "a" "b" ];
    };
    # Struct members show up as sub-options, for use in the options manual
    testMemberDocs = {
      expr =
        let
          docs = lib.optionAttrSetToDocList (treefmt [ ]).options.treefmt;
        in
        lib.elem "treefmt.formatters.*.treefmt.command" (map (o: o.name) docs);
      expected = true;
    };
  };
}

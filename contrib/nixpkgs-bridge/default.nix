# Expose an adios module as a nixpkgs module.
{ lib, adios }:
let
  inherit (lib) types;

  valuesOf = map (def: def.value);

  # Types declared with `typedef` have no structure.
  structureOf = type: if type ? structure then type.structure { } else { };

  # Change the merged value of a nixpkgs type.
  # `evalModules` rebuilds types that contain submodules through `substSubModules`,
  # so the change must also apply to the rebuilt type.
  mapMerged =
    f: base:
    base
    // {
      merge = loc: defs: f loc (base.merge loc defs);
      substSubModules = m: mapMerged f (base.substSubModules m);
      # The default `typeMerge` drops the change. Refuse to merge duplicate declarations instead.
      typeMerge = _: null;
    };

  # Validate the merged value with the adios type.
  verified =
    type:
    mapMerged (
      loc: value:
      let
        err = type.verify value;
      in
      if err == null then value else throw "The option `${lib.showOption loc}` is invalid: ${err}"
    );

  # A type without a nixpkgs equivalent. Multiple definitions must be equal.
  opaque =
    type:
    lib.mkOptionType {
      inherit (type) name;
      description = type.name;
      check = v: type.verify v == null;
      merge = lib.mergeEqualOption;
    };

  isOptionalMember = struct: member: !struct.total || (structureOf member).kind or null == "optionalAttr";

  # Name of the internal submodule option that lists the undefined optional members.
  unsetName = "_adiosUnset";

  structType =
    struct:
    let
      optional = lib.attrNames (lib.filterAttrs (_: isOptionalMember struct) struct.members);
    in
    mapMerged (_: value: removeAttrs value (value.${unsetName} ++ [ unsetName ])) (
      types.submodule (
        { options, ... }:
        {
          freeformType = if struct.unknown then types.lazyAttrsOf types.anything else null;
          options = lib.mapAttrs (_: member: lib.mkOption { type = toType member; }) struct.members // {
            ${unsetName} = lib.mkOption {
              internal = true;
              visible = false;
              readOnly = true;
              type = types.listOf types.str;
              default = lib.filter (name: !options.${name}.isDefined) optional;
            };
          };
        }
      )
    );

  unionType =
    members:
    let
      base = types.oneOf (map toType members);
    in
    base
    // {
      # `oneOf` selects a member with a shallow check, which can not tell `listOf int` from
      # `listOf string`. Prefer a member that accepts all definitions in full.
      merge =
        loc: defs:
        let
          matches = lib.filter (t: lib.all (v: t.verify v == null) (valuesOf defs)) members;
        in
        if matches != [ ] then (toType (lib.head matches)).merge loc defs else base.merge loc defs;
    };

  constructors = {
    string = _: types.str;
    int = _: types.int;
    float = _: types.float;
    number = _: types.number;
    bool = _: types.bool;
    any = _: types.raw;
    attrs = _: types.attrsOf types.anything;
    list = _: types.listOf types.raw;
    derivation = _: types.package;
    listOf = s: types.listOf (toType s.elem);
    attrsOf = s: types.attrsOf (toType s.elem);
    option = s: types.nullOr (toType s.elem);
    optionalAttr = s: toType s.elem;
    enum = s: types.enum s.elems;
    union = s: unionType s.types;
    struct = structType;
  };

  # Convert an adios type to a nixpkgs type.
  toType =
    type:
    let
      structure = structureOf type;
      kind = structure.kind or null;
    in
    if constructors ? ${toString kind} then constructors.${kind} structure else opaque type;

  # Convert an adios option to a nixpkgs option, given a function that returns its default.
  toOption =
    option: default:
    let
      base = toType option.type;
    in
    lib.mkOption (
      {
        type = verified option.type (
          if option ? merge then
            lib.mkOptionType {
              inherit (option.type) name;
              description = option.type.name;
              merge = _: defs: option.merge (valuesOf defs);
            }
          else
            base
        );
      }
      // lib.optionalAttrs (option ? description) { inherit (option) description; }
      // lib.optionalAttrs (option ? example) { inherit (option) example; }
      // lib.optionalAttrs (option ? default || option ? defaultFunc) { inherit default; }
      // lib.optionalAttrs (option ? defaultText || option ? defaultFunc) {
        # Do not evaluate computed defaults to render documentation.
        defaultText = option.defaultText or (lib.literalMD "computed from other options");
      }
    );
in
{
  inherit toType;

  toNixpkgs =
    {
      # Adios module, or a function that takes adios and returns one
      module,
      # Option path to declare the options at
      at,
      # Function from nixpkgs module arguments to the option values of each adios input
      inputs ? (_: { }),
      # Function from the `impl` result to nixpkgs config
      config,
    }:
    let
      def = if lib.isFunction module then module adios else module;
    in
    moduleArgs@{ options, ... }:
    let
      # User definitions only. Adios computes the defaults.
      # `isDefined` forces the default, which would cause infinite recursion.
      definitions =
        decls: opts: cfg:
        lib.concatMapAttrs (
          name: decl:
          if decl ? options then
            { ${name} = definitions decl.options opts.${name} cfg.${name}; }
          else
            lib.optionalAttrs (opts.${name}.highestPrio < (lib.mkOptionDefault null).priority) {
              ${name} = cfg.${name};
            }
        ) decls;

      inputValues = inputs moduleArgs;

      tree =
        adios
          {
            modules = {
              self = def // {
                inputs = lib.mapAttrs (name: input: input // { path = "/inputs/${name}"; }) (def.inputs or { });
              };
              inputs.modules = lib.mapAttrs (_: values: {
                options = lib.mapAttrs (_: _: { type = adios.types.any; }) values;
              }) inputValues;
            };
          }
          {
            options = {
              "/self" = definitions def.options (lib.getAttrFromPath at options) (
                lib.getAttrFromPath at moduleArgs.config
              );
            }
            // lib.mapAttrs' (name: lib.nameValuePair "/inputs/${name}") inputValues;
          };

      inherit (tree.modules) self;

      declare =
        path:
        lib.mapAttrs (
          name: option:
          let
            path' = path ++ [ name ];
          in
          if option ? options then
            declare path' option.options
          else
            toOption option (lib.getAttrFromPath path' self.args.options)
        );
    in
    {
      options = lib.setAttrByPath at (declare [ ] def.options);
      config = config (self { });
    };
}

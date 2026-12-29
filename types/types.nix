/*
  A tiny & fast composable type system for Nix, in Nix.

  Named after the [little penguin](https://www.doc.govt.nz/nature/native-animals/birds/birds-a-z/penguins/little-penguin-korora/).

  # Features

  - Types
    - Primitive types (`string`, `int`, etc)
    - Polymorphic types (`union`, `attrsOf`, etc)
    - Struct types

  # Basic usage

  - Verification

  Basic verification is done with the type function `verify`:
  ``` nix
  { korora }:
  let
    t = korora.string;

    value = 1;

    # Error contains the string "Expected type 'string' but value '1' is of type 'int'"
    error = t.verify 1;

  in if error != null then throw error else value
  ```
  Errors are returned as a string.
  On success `null` is returned.

  - Checking (assertions)

  For convenience you can also check a value on-the-fly:
  ``` nix
  { korora }:
  let
    t = korora.string;

    value = 1;

    # Same error as previous example, but `check` throws.
    value = t.check value value;

  in value
  ```

  On error `check` throws. On success it returns the value that was passed in.

  - Introspection

  Built-in types have a `structure` function that describes how the type is composed:
  ``` nix
  ((korora.listOf korora.string).structure { }).kind      # "listOf"
  ((korora.listOf korora.string).structure { }).elem.name # "string"
  ```
  `kind` is the name of the type constructor. The other attributes depend on the kind:
  - `listOf`, `attrsOf`, `option` & `optionalAttr`: `elem`
  - `union`, `intersection` & `tuple`: `types`
  - `enum`: `elems`
  - `struct`: `members`, `total` & `unknown`

  Types declared with `typedef` & `typedef'` have no `structure`.
  `structure` does not describe custom struct verification functions, so use `verify` to validate values.

  # Examples
  For usage example see [tests.nix](./tests.nix).

  # Reference
*/
let
  inherit (builtins)
    typeOf
    isString
    isFunction
    isAttrs
    isList
    all
    attrValues
    isPath
    head
    split
    concatStringsSep
    any
    isInt
    isFloat
    isBool
    attrNames
    elem
    foldl'
    elemAt
    length
    genList
    ;

  isDerivation = value: isAttrs value && (value.type or null == "derivation");

  optionalElem = cond: e: if cond then [ e ] else [ ];

  joinKeys = list: concatStringsSep ", " (map (e: "'${e}'") list);

  toPretty = (import ./lib.nix).toPretty { indent = "    "; };

  typeError = name: v: "Expected type '${name}' but value '${toPretty v}' is of type '${typeOf v}'";

  # Builtin primitive checkers return a bool for indicating errors but we return option<str>
  wrapBoolVerify =
    name: verify: v:
    if verify v then null else typeError name v;

  # Wrap builtins.all to return option<str>, with string on error.
  all' =
    func: list:
    if all (v: func v == null) list then
      null
    else
      # If an error was found, run the checks again to find the first error to return.
      (
        let
          recurse =
            i:
            let
              v = elemAt list i;
            in
            if func v != null then func v else recurse (i + 1);
        in
        recurse 0
      );

  # Attach a machine-readable description of how a type is composed.
  # This is a function because types can be recursive, and error messages pretty-print types in full.
  withStructure = structure: type: type // { structure = _: structure; };

  addErrorContext = context: error: if error == null then null else "${context}: ${error}";

  fix =
    f:
    let
      x = f x;
    in
    x;

in
fix (self: {

  # Utility functions

  /*
    Declare a custom type using a bool function
  */
  typedef =
    # Name of the type as a string
    name:
    # Verification function returning a bool.
    verify:
    assert isFunction verify;
    self.typedef' name (wrapBoolVerify name verify);

  /*
    Declare a custom type using an option<str> function.
  */
  typedef' =
    # Name of the type as a string
    name:
    # Verification function returning null on success & a string with error message on error.
    verify:
    assert isFunction verify;
    {
      inherit name verify;
      check = v: v2: if verify v == null then v2 else throw (verify v);

      # The name of the type without polymorphic metadata
      __name = head (split "<" name);
    };

  # Primitive types

  /*
    String
  */
  string = withStructure { kind = "string"; } (self.typedef "string" isString);

  /*
    Type alias for string
  */
  str = self.string;

  /*
    Any
  */
  any = withStructure { kind = "any"; } (self.typedef' "any" (_: null));

  /*
    Never
  */
  never = withStructure { kind = "never"; } (self.typedef "never" (_: false));

  /*
    Int
  */
  int = withStructure { kind = "int"; } (self.typedef "int" isInt);

  /*
    Single precision floating point
  */
  float = withStructure { kind = "float"; } (self.typedef "float" isFloat);

  /*
    Either an int or a float
  */
  number = withStructure { kind = "number"; } (self.typedef "number" (v: isInt v || isFloat v));

  /*
    Bool
  */
  bool = withStructure { kind = "bool"; } (self.typedef "bool" isBool);

  /*
    Null
  */
  null = withStructure { kind = "null"; } (self.typedef "null" isNull);

  /*
    Attribute with undefined attribute types
  */
  attrs = withStructure { kind = "attrs"; } (self.typedef "attrs" isAttrs);

  /*
    Attribute with undefined element types
  */
  list = withStructure { kind = "list"; } (self.typedef "list" isList);

  /*
    Function
  */
  function = withStructure { kind = "function"; } (self.typedef "function" isFunction);

  /*
    Path
  */
  path = withStructure { kind = "path"; } (self.typedef "path" isPath);

  /*
    Value that may not technically be a path, but has path-like properties
    Either an actual path `./foo`, a derivation, or a string
  */
  pathLike = withStructure { kind = "pathLike"; } (
    self.typedef "pathLike" (v: isPath v || isDerivation v || isString v)
  );

  /*
    Derivation
  */
  derivation = withStructure { kind = "derivation"; } (self.typedef "derivation" isDerivation);

  # Polymorphic types

  /*
    Type
  */
  type = withStructure { kind = "type"; } (
    self.typedef "type" (
      v: isAttrs v && v ? name && isString v.name && v ? verify && isFunction v.verify
    )
  );

  /*
    Option<t>
  */
  option =
    # Null or t
    t:
    let
      name = "option<${t.name}>";
      inherit (t) verify;
      withErrorContext = addErrorContext "in ${name}";
    in
    withStructure {
      kind = "option";
      elem = t;
    } (
      self.typedef' name (v: if v == null then null else withErrorContext (verify v))
    );

  /*
    listOf<t>
  */
  listOf =
    # Element type
    t:
    let
      name = "listOf<${t.name}>";
      inherit (t) verify;
      withErrorContext = addErrorContext "in ${name} element";
    in
    withStructure {
      kind = "listOf";
      elem = t;
    } (
      self.typedef' name (v: if !isList v then typeError name v else withErrorContext (all' verify v))
    );

  /*
    listOf<t>
  */
  attrsOf =
    # Attribute value type
    t:
    let
      name = "attrsOf<${t.name}>";
      inherit (t) verify;
      withErrorContext = addErrorContext "in ${name} value";
    in
    withStructure {
      kind = "attrsOf";
      elem = t;
    } (
      self.typedef' name (
        v: if !isAttrs v then typeError name v else withErrorContext (all' verify (attrValues v))
      )
    );

  /*
    union<types...>
  */
  union =
    # Any of <t>
    types:
    assert isList types;
    let
      name = "union<${concatStringsSep "," (map (t: t.name) types)}>";
      funcs = map (t: t.verify) types;
    in
    withStructure {
      kind = "union";
      inherit types;
    } (
      self.typedef name (v: any (func: func v == null) funcs)
    );

  /*
    intersection<types...>
  */
  intersection =
    # All of <t>
    types:
    assert isList types;
    let
      name = "intersection<${concatStringsSep "," (map (t: t.name) types)}>";
      funcs = map (t: t.verify) types;
    in
    withStructure {
      kind = "intersection";
      inherit types;
    } (
      self.typedef name (v: all (func: func v == null) funcs)
    );

  /*
    rename<name, type>

    Because some polymorphic types such as attrsOf inherits names from it's
    sub-types we need to erase the name to not cause infinite recursion.

    #### Example:
    ``` nix
    myType = types.attrsOf (
      types.rename "eitherType" (types.union [
        types.string
        myType
      ])
    );
    ```
  */
  rename =
    name: type:
    self.typedef' name type.verify
    // (if type ? structure then { inherit (type) structure; } else { });

  /*
    struct<name, members...>

    #### Example
    ``` nix
    korora.struct "myStruct" {
      foo = types.string;
    }
    ```

    #### Features

    - Totality

    By default, all attribute names must be present in a struct. It is possible to override this by specifying _totality_. Here is how to do this:
    ``` nix
    (korora.struct "myStruct" {
      foo = types.string;
    }).override { total = false; }
    ```

    This means that a `myStruct` struct can have any of the keys omitted. Thus these are valid:
    ``` nix
    let
      s1 = { };
      s2 = { foo = "bar"; }
    in ...
    ```

    - Unknown attribute names

    By default, unknown attribute names are allowed.

    It is possible to override this by specifying `unknown`.
    ``` nix
    (korora.struct "myStruct" {
      foo = types.string;
    }).override { unknown = false; }
    ```

    This means that
    ``` nix
    {
      foo = "bar";
      baz = "hello";
    }
    ```
    is normally valid, but not when `unknown` is set to `false`.

    Because Nix lacks primitive operations to iterate over attribute sets dynamically without
    allocation this function allocates one intermediate attribute set per struct verification.

    - Custom invariants

    Custom struct verification functions can be added as such:
    ``` nix
    (types.struct "testStruct2" {
      x = types.int;
      y = types.int;
    }).override {
      verify = v: if v.x + v.y == 2 then "VERBOTEN" else null;
    };
    ```

    #### Function signature
  */
  struct =
    # Name of struct type as a string
    name:
    # Attribute set of type definitions.
    members:
    assert isAttrs members;
    let
      names = attrNames members;
      withErrorContext = addErrorContext "in struct '${name}'";

      mkStruct' =
        {
          total ? true,
          unknown ? true,
          verify ? null,
        }:
        assert isBool total;
        assert isBool unknown;
        assert verify != null -> isFunction verify;
        let
          optionalFuncs =
            optionalElem (!unknown) (
              v:
              if removeAttrs v names == { } then
                null
              else
                "keys [${joinKeys (attrNames (removeAttrs v names))}] are unrecognized, expected keys are [${joinKeys names}]"
            )
            ++ optionalElem (verify != null) verify;

          # Turn member verifications into a list of verification functions with their verify functions
          # already looked up & with error contexts already computed.
          verifyAttrs =
            let
              funcs = map (
                attr:
                let
                  memberType = members.${attr};
                  inherit (memberType) verify;
                  withErrorContext = addErrorContext "in member '${attr}'";
                  missingMember = "missing member '${attr}'";
                  isOptionalAttr = memberType.__name == "optionalAttr";
                in
                v:
                (
                  if v ? ${attr} then
                    withErrorContext (verify v.${attr})
                  else if total && (!isOptionalAttr) then
                    missingMember
                  else
                    null
                )
              ) names;
            in
            v:
            if all (func: func v == null) funcs then
              null
            else
              (
                # If an error was found, run the checks again to find the first error to return.
                foldl' (
                  acc: func:
                  if acc != null then
                    acc
                  else if func v != null then
                    func v
                  else
                    null
                ) null funcs
              );

          verify' =
            if optionalFuncs == [ ] then
              verifyAttrs
            else
              let
                allFuncs = [ verifyAttrs ] ++ optionalFuncs;
              in
              v:
              foldl' (
                acc: func:
                if acc != null then
                  acc
                else if func v != null then
                  func v
                else
                  null
              ) null allFuncs;

        in
        (self.typedef' name (v: withErrorContext (if !isAttrs v then typeError name v else verify' v)))
        // {
          override = mkStruct';
          structure = _: {
            kind = "struct";
            inherit members total unknown;
          };
        };
    in
    mkStruct' { };

  /*
    optionalAttr<t>
  */
  optionalAttr =
    t:
    let
      name = "optionalAttr<${t.name}>";
      inherit (t) verify;
      withErrorContext = addErrorContext "in ${name}";
    in
    withStructure {
      kind = "optionalAttr";
      elem = t;
    } (
      self.typedef' name (v: withErrorContext (verify v))
    );

  /*
    enum<name, elems...>
  */
  enum =
    # Name of enum type as a string
    name:
    # List of allowable enum members
    elems:
    assert isList elems;
    withStructure {
      kind = "enum";
      inherit elems;
    } (
      self.typedef' name (
        v: if elem v elems then null else "'${toPretty v}' is not a member of enum '${name}'"
      )
    );

  /*
    tuple<elems...>
  */
  tuple =
    # List of tuple memeber types
    members:
    assert isList members;
    let
      name = "tuple<${concatStringsSep ", " (map (t: t.name) members)}>";
      withErrorContext = addErrorContext "in ${name}";
      len = length members;
      funcs = map (t: t.verify) members;
      verifyValue =
        v: i:
        if i == len then null
        else if (elemAt funcs i) (elemAt v i) != null then ("in element ${toString i}: ${(elemAt funcs i) (elemAt v i)}")
        else verifyValue v (i + 1);
    in
    withStructure {
      kind = "tuple";
      types = members;
    } (
      self.typedef' name (
        v:
        if ! isList v then typeError name v
        else if (length v) != len then "Expected tuple to have length ${toString len} but value '${toPretty v}' has length ${toString (length v)}"
        else withErrorContext (verifyValue v 0)
      )
    );

  /*
    Create a wrapped type checked function.
  */
  defun =
    name: args: T: f:
    let
      errorPrefix = "while calling '${name}'";
    in
    foldl'
      (
        fun: idx:
        let
          type = elemAt args idx;
        in
        value:
        if type.verify value != null then
          throw "${errorPrefix}: while checking argument ${toString idx}: ${type.verify value}"
        else
          fun value
      )
      (
        arg:
        let
          value = f arg;
          err = T.verify value;
        in
        if err != null then throw "${errorPrefix}: while checking return type: ${err}" else value
      )
      (
        genList (i: i) (length args)
      );
})

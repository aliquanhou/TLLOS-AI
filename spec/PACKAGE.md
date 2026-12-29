# TLL OS Package System Specification

**Version**: 1.2
**Status**: FROZEN (basic)

---

## 1. Overview

TLL has a basic package system for organizing modules and resolving imports. It
shares one manifest format with the rest of the toolchain: `tll.json`. There is no
second manifest dialect.

---

## 2. Package Manifest (`tll.json`)

A package is a directory containing a `tll.json` file:

```json
{
  "schema_version": "1.0.0",
  "name": "my-package",
  "version": "1.0.0",
  "description": "My TLL package",
  "kind": "library",
  "entry": "src/main.tll",
  "sources": ["src"],
  "dependencies": []
}
```

### 2.1 Fields used for resolution

| Field | Required | Description |
|-------|----------|-------------|
| `name` | Yes | Package name |
| `version` | Yes | Semantic version |
| `entry` | Yes for a package | Entry file, resolved relative to the manifest |
| `description` | No | Human-readable description |
| `dependencies` | No | List of package names; reserved, see §5 |

The complete manifest schema, including required fields, defaults and path rules, is
[`spec/templates/tll-json.schema.json`](templates/tll-json.schema.json) and the
contract that explains it is [`spec/templates/TEMPLATE_SPEC.md`](templates/TEMPLATE_SPEC.md).

---

## 3. Package Resolution

### 3.1 Lookup Order

When importing a bare package name (e.g., `from "mylib" import foo`):

1. Check `./node_modules/mylib/`
2. Check `../node_modules/mylib/`
3. Walk up the directory tree checking `node_modules/`
4. Check the global package cache
5. If not found: compile error

The `node_modules` directory name is inherited from the resolution algorithm; nothing
in the toolchain depends on Node.js.

### 3.2 Entry Resolution

For a package directory:

1. Read `tll.json` and use its `entry` field
2. If there is no manifest, or it declares no `entry`, look for `main.tll` or `index.tll`
3. If not found: compile error

---

## 4. Package Structure

```
my-package/
├── tll.json
├── src/
│   ├── main.tll
│   └── utils.tll
├── tests/
│   └── test_main.tll
└── README.md
```

`src/` and `tests/` are conventions, not requirements: `entry` and `sources` in the
manifest decide what is compiled.

---

## 5. Limitations (v1.2)

The package system is basic:

| Feature | Status |
|---------|--------|
| Local packages | Supported |
| Remote packages | Not supported (no registry) |
| Version constraints | Not supported; `dependencies` must be `[]` until a resolver exists |
| Lock file | Not supported |
| Transitive dependencies | Basic resolution |
| Package publishing | Not supported |
| Scoped packages | Not supported |

A non-empty `dependencies` array is rejected today on purpose: the field is reserved
and a declared dependency that nothing resolves would be a silent lie.

Remote package registry and full dependency management are planned for future
versions.

# RELEASE-SPEC — 发行版号与字节码版本

TOOL-003。这份规范只回答两件事：**一次发行里有哪些版本号**，以及**它们各自什么时候动**。

## 1. 两个号，不能合并成一个

| 号 | 位置 | 说什么 | 谁读 |
| --- | --- | --- | --- |
| 发行版号 `release_version` | `tll.json` 的 `version` | 这一版语言是什么：语法、stdlib、工具链 | 人、包管理器、`scripts/release.ps1` |
| 字节码版本 `bytecode_version` | 容器里的 `bytecodeVersion` 字段 | 这个 `.tllbc` 怎么读 | `host/c/json.c` 加载器 |

两者必须**分别标注**。常见的错误是只留一个号，于是"用新 VM 读旧字节码会怎样"变成无法回答的问题。

## 2. 字节码版本有三处真源，必须一致

| 位置 | 形式 | 角色 |
| --- | --- | --- |
| `compiler/codegen.tll` | 字符串字面量 `bytecodeVersion: "1.2"` | 产出容器时写进去的那个值 |
| `host/c/tllvm.h` | `TLL_BYTECODE_MAJOR 1` / `TLL_BYTECODE_MINOR 2` | 引擎认得的那个值 |
| `scripts/release.ps1` / `verify-release.ps1` | 读上面两处并比对 | 不一致就红，不许悄悄发行 |

三处不一致的后果不是编译错误，而是"编译器产出的容器，引擎读不了"——只有到运行期才炸。
所以门禁在打包前就比，不从产物推。

> 历史遗留：`host/c/json.c` 的注释原来引用了 `spec/BYTECODE.md`，那个文件从来没存在过。
> 现在指向本文件。

## 3. 什么时候动哪个号

| 改动 | release_version | bytecode_version |
| --- | --- | --- |
| 改 stdlib 实现、修 bug | patch +1 | 不动 |
| 加语法糖 / 加内置函数（不改容器） | minor +1 | 不动 |
| 往容器里加字段、加指令码、改编码 | minor +1 | **minor +1** |
| 删字段、改字段语义、改调用约定 | major +1 | **major +1** |

规则只有一条：只要"旧引擎能不能读新容器"这个问题的答案变了，`bytecode_version` 就必须动。

## 4. 加载器的协商规则（`host/c/json.c`，已实现）

| 容器里的 `bytecodeVersion` | 引擎行为 |
| --- | --- |
| 字段不存在 | 视为 1.1（该字段出现之前的产物），接受 |
| major > 引擎 major | **拒绝**：`bytecode version X is newer than this engine; upgrade the engine` |
| major == 引擎 major，minor > 引擎 minor | 接受，但打 warning：按 best-effort 读 |
| major == 引擎 major，minor <= 引擎 minor | 接受，无提示（格式是只追加的） |
| 字段不是字符串 | 拒绝：`invalid bytecode format: bytecodeVersion must be a string` |

## 5. 发行产物

`scripts/release.ps1` 产出 `dist/releases/release-<release_version>/`：

```
bin/tllvm.exe          引擎
bin/tllc.tllbc         自举出来的编译器
compiler/**            编译器源码（拿到包的人可以自己重编译，不必只信这个二进制）
stdlib/**              标准库源码
tll.json               项目清单
VERSION.json           机器读：两个号 + git 提交 + 每个文件的 sha256
VERSION.txt            人读：第 1 行 tllos <release>，第 2 行 bytecode <bc>
```

`VERSION.txt` 前两行的形状是门禁判据的一部分：两个号必须并列出现，缺一个就红。

## 6. 门禁

`scripts/verify-release.ps1` 验四件事：

1. 两个号都标了、格式对（semver / major.minor）、且**不是同一个值**
2. 三处真源一致（`tll.json` / `codegen.tll` / `tllvm.h`），并且从产物 `.tllbc` 里读出的
   `bytecodeVersion` 与之一致
3. 清单里每个文件的存在性、字节数、sha256 全部对得上；目录里不许有清单外的文件
4. 把包**单独**拿出来用：`bin/tllvm.exe bin/tllc.tllbc compile` 一个临时写的 `.tll`，
   再跑出来，输出必须是 `release-probe 42`

第 4 条是这份门禁的重点。只验哈希不验可用性，等于验了一个压缩包。

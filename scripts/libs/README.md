用于存放脚本内置工具的脚本

引用方式必须为：

```shell
. "$CRASHDIR"/libs/xxx.sh
```

返回码必须是return x而不能是exit x

此处脚本内容不应包含文字输出和log输出

`webget` 和 `web_get_lite` 在子 shell 中执行，临时代理和内部变量不会修改调用者环境。下载文件、标准输出和退出码仍按原有接口传递。

`webget` 成功返回 0，失败统一返回 1，不透传 wget 的 4、8 等退出码。使用 curl 下载时，只有 curl 退出码为 0 且 HTTP 状态码为 200 才算成功。失败时只删除本次调用新建的普通文件，调用前已存在的文件、符号链接和设备文件（如 `/dev/null`）不会被删除。GNU Wget 会在下载开始前清空已存在的目标文件，需要保留旧文件时应先下载到临时路径。

`get_bin` 从 `dev` 分支下载 `rules/` 和 `public/`。未设置 `url_id` 时，只替换 `update_url` 末尾的 `master` 或 `stable` 分支，其他自定义地址保持原样。

`web_save.sh` 中的 `get_save_file`、`get_save` 和 `web_save` 均在子 shell 中执行，隔离临时变量、代理环境与清理 `trap`，全程通过临时文件处理响应，避免将完整 `/proxies` JSON 展开为 shell 参数触发 `Argument list too long`：

- `get_save_file`：下载到调用方指定的输出路径，隔离代理环境并校验传输成功（curl 需退出码为 0 且 HTTP 200；wget 延续 `--method` 检测分支，按 `--help` 能力追加 `--proxy=off`、`--timeout`、`--tries`、`--max-redirect` 以兼容 GNU Wget、Wget2 与 OpenWrt `uclient-fetch`）及响应非空且非 `{}`；失败时仅清理本次新建的输出文件并返回 1。
- `get_save`：兼容原有 stdout 管道接口（如 `menus/override.sh`），内部使用独占临时目录调用 `get_save_file` 后通过 `cat` 输出，透传失败状态并自动清理。
- `web_save`：针对 Mihomo/sing-box `/proxies` JSON 结构做流式校验并提取非默认 `Selector` 节点（沿用现有 `group,now` 文本格式：策略组名按 JSON 解码以匹配 `web_restore` URL 路径，节点值保留 JSON 转义供请求体还原，无法单行无歧义表示的含 LF/CR/NUL 组名则拒绝提交），同时核对落盘字节数防止 BusyBox `awk` 空间不足时静默截断；内容未变化时不写闪存，有变化时在同一目录通过暂存文件原子替换 `configs/web_save` 并保持权限；下载、解析、比较或写入失败均返回 1 并保留原配置。

在仓库根目录运行回归测试：

```sh
sh tests/test_webget_proxy_scope.sh
sh tests/test_webget_curl_exit.sh
sh tests/test_webget_wget_exit.sh
sh tests/test_get_bin_branch.sh
sh tests/test_web_save.sh
```
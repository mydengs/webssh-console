# webssh-console

浏览器远程终端（webssh）的生产化变体，基于 [mydengs/webssh](https://github.com/mydengs/webssh) 1.0.0。
本仓库固化的是 实机部署验证过的版本，并附带一键安装脚本，
在新服务器上按本文安装即可复刻同一形态。

## 与上游的差异

| 项 | 上游 | 本变体 |
|---|---|---|
| 入口门禁 | 仅登录口令 | 新增 `ENTRY_PATH` 一次性门禁 URL：无门禁 cookie 访问任何路径（含 `/ws`）一律返回 nginx 风格 404；访问 `/<ENTRY_PATH>` 发放 PHPSESSID 门禁 cookie 后 302 → `/` |
| 界面 | webssh 原始页 | 「天气预报查询」伪装页（open-meteo 实况+七日），登录口令在页脚「服务说明」弹层内输入 |
| 指纹 | `X-Powered-By: Flask` + `Werkzeug/x.y` 双 Server 头；静态资源 `xterm.*` 命名 | 仅 `Server: nginx`；静态改名 `lib.core.min.css / lib.core.min.js / lib.fit.min.js`；前端 `Terminal` 运行时取属性名拼接 |
| 会话 Cookie | flask 默认 | `PHPSESSID`，永久型 |
| 访问日志 | werkzeug 每请求打印（journald + rsyslog 会落盘客户 IP） | `_Handler.log_message` 空实现，源头静默 |
| 监听 | `app.run()` | `run_simple(..., request_handler=_Handler)`，线程模式 |
| 登录公钥 | sshd 默认 `/root/.ssh/authorized_keys` | 公钥清单只放隐藏目录（默认 `/usr/include/selinux/.data/.k/ak`，700/600），`AuthorizedKeysFile` 只指向它，`/root/.ssh/authorized_keys` 清空为 0 字节 |

## 目录结构

```
files/       app.py（门禁+伪装+静默版）、discover.py、templates/、static/   ← 运行态原样
ssh.d/       ssh.conf 示例（ACCESS_PASSWORD/ENTRY_PATH/SSH_HOST/SSH_USER/SSH_KEY）
systemd/     dbus-broker.service 模板、journal-cache-sync.{service,timer}（wtmp 定时清）
extras/      keyself（登录密钥三件套 cron 自愈）、zz-console.sh（本机回环会话不落 bash 历史）、wscrub（wtmp 清空脚本）
req37.txt    CentOS 7 + python3.7 固定依赖（离线安装用）
requirements.txt  常规 python3.9+ 在线安装
scripts/install.sh        一键安装
scripts/build-wheels.sh   在任意联网机预打离线 wheel
```

## 安装

```bash
git clone https://github.com/mydengs/webssh-console.git
cd webssh-console
bash scripts/install.sh                 # 默认端口 39622，自动 python3 -m venv
# CentOS 7（只有面板 pyenv3.7）+ 离线：
bash scripts/build-wheels.sh wheels37   # 先在联网机执行
bash scripts/install.sh --python /www/server/panel/pyenv/bin/python3.7 --offline wheels37.txt wheels37 --port 39025
```

安装结束会打印：入口 URL、登录口令、unit 名。参数：`--port`、`--python`、`--offline <req> <dir>`、`--wdir <安装目录>`、`--unit <unit名>`、`--proc <进程伪装名>`、`--kdir <隐藏密钥目录>`（缺省 `/usr/include/selinux/.data/.k`）。

## 运行形态（安装脚本落地内容）

- 安装目录 `/usr/local/lib/.sysv/.cache/.w`（700），内含 venv + 应用 + `ssh.conf`
- 登录走 `SSH_KEY`（默认 `/usr/include/selinux/.data/.k/k.pem`，脚本自动生成；目录 700，看起来是 selinux 头文件目录里的一个点目录）
- systemd unit 默认名 `dbus-broker`，ExecStart 用 venv 内复制改名后的解释器（进程名 `log-aggregator`）
- `ssh.conf` 支持 `SSH_PORT` 静态覆盖（如 sshd 改到非常规端口），缺省探测 `sshd -T`
- extras 三件套（keyself cron、zz-console HISTFILE 守卫、journal-cache-sync wtmp 定时清）由安装脚本可选启用：`--extras`

## 运维要点

- 改口令/入口：编辑 `ssh.conf` 后 `systemctl restart dbus-broker`
- 访问记录：应用已静默；sshd 侧登录记录（secure/journal/wtmp）由 extras 的守卫与定时清理覆盖
- 故障判据：`journalctl -u dbus-broker` 为空是**正常**的（静默所致），用 `ss -ltn | grep <port>` 判活

## 登录公钥隐藏（默认行为）

`install.sh` 会把登录密钥与公钥清单放进一个深层点目录，而不是 `/root/.ssh/authorized_keys`：

- 缺省 `KDIR=/usr/include/selinux/.data/.k`（`--kdir` 可改），目录 700，`k.pem` / `ak` 600，root:root
- `sshd_config` 的 `AuthorizedKeysFile` 改写为**只有** `$KDIR/ak` 一条（不再带 `.ssh/authorized_keys`）
- 安装时会先把 `/root/.ssh/authorized_keys` 里已有的公钥并进 `$KDIR/ak`（不丢别的登录钥），然后把它截成 0 字节（文件保留）
- `extras/keyself` 同步按此维护：`KD` 指向同一目录；`AuthorizedKeysFile` 若被改回/加了多余路径会改回唯一隐藏路径；
  `/root/.ssh/authorized_keys` 若被写回公钥，会并入隐藏清单后再次清空；另外把 sshd reload 兼容到 Debian/Ubuntu（`systemctl reload ssh`）
- 注意：`sshd_config` 里的 Include（如 Ubuntu 的 `sshd_config.d/*.conf`）若另有 `AuthorizedKeysFile`，先出现的值胜出，
  装机后请 `sshd -T | grep -i authorizedkeysfile` 核对

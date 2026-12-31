# 从终端复现

在仓库根目录运行 `moon testcli test CLI.md` 或 `moon testcli test --target native CLI.md`。
下面的 `moonx` 是测试工具识别的本地命令。手工复现时，用 `moon run cmd/main --target native --` 替换 `moonx nanami131/moonsystemd/cmd/main`。

## 一份可以放行的配置

三个入口都能找到同一个服务。目录和单个文件都可以检查。

```mooncram nanami131/moonsystemd
$ moonx nanami131/moonsystemd/cmd/main audit --fail-on warning examples/rollout/before
collect.service  exposure_score=4.6/10
collect.path -> collect.service [exact]
collect.socket -> collect.service [exact]
collect.timer -> collect.service [exact]
4 units, 0 errors, 0 warnings

$ moonx nanami131/moonsystemd/cmd/main audit examples/hardened.service
hardened.service  exposure_score=0/10
1 units, 0 errors, 0 warnings
```

## 两个覆盖文件引入了什么

`[1]` 表示期望的进程退出码。报告依然完整，第一条错误指向新加的顺序约束。

```mooncram nanami131/moonsystemd
$ moonx nanami131/moonsystemd/cmd/main audit --fail-on error examples/rollout/after
collect.service  exposure_score=6.7/10
collect.service  apply examples/rollout/after/collect.service.d/40-compat.conf
collect.socket  apply examples/rollout/after/collect.socket.d/50-network.conf
collect.path -> collect.service [exact]
collect.socket -> collect@.service [missing]
collect.timer -> collect.service [exact]
examples/rollout/after/collect.service.d/40-compat.conf:2:1: error [ordering-cycle] Ordering cycle including an implicit activation dependency: collect.path -> collect.service -> collect.path
examples/rollout/after/collect.service.d/40-compat.conf:5:1: warning [root-user] Service runs as root. Use User= or DynamicUser=yes when possible.
examples/rollout/after/collect.service.d/40-compat.conf:7:1: warning [persistent-timer-service] collect.timer can fire repeatedly, but collect.service stays active after exit. A later expiry will not restart an active unit.
examples/rollout/after/collect.socket.d/50-network.conf:3:1: error [incompatible-accept] Accept=yes requires a connection-oriented listener. Review ListenDatagram= or use Accept=no.
examples/rollout/after/collect.socket.d/50-network.conf:4:1: warning [orphan-socket] Orphan socket collect.socket: target collect@.service is missing from the supplied units
4 units, 2 errors, 3 warnings
[1]

$ moonx nanami131/moonsystemd/cmd/main diff --fail-on regression --format json examples/rollout/before examples/rollout/before
{"changes":[],"introduced":[],"resolved":[],"regression":false}

$ moonx nanami131/moonsystemd/cmd/main diff --fail-on regression --format json examples/rollout/before examples/rollout/after
{"changes":*"name":"collect.service",*,"regression":true} (glob)
[1]
```

## 解析与错误码

```mooncram nanami131/moonsystemd
$ moonx nanami131/moonsystemd/cmd/main parse --dropin examples/10-replace.conf --instance blue --json examples/queue-worker@.service
{"name":"queue-worker@blue.service","sections":{"Unit":{"Description":"Queue blue on queue-worker@blue.service"},"Service":{"Type":"simple","User":"worker","ExecStart":["/opt/bin/new-worker blue --role=worker --literal=%i"],"Environment":["MODE=live"],"NoNewPrivileges":"yes","CapabilityBoundingSet":[]}}}

$ moonx nanami131/moonsystemd/cmd/main timespan --json 2h30min
{"microseconds":9000000000,"normalized":"2h 30min"}

$ moonx nanami131/moonsystemd/cmd/main calendar --from 2026-12-31T23:59:59Z --iterations 2 --json 'Mon..Fri *-*~01 18:00:00'
{"normalized":"Mon..Fri *-*~01 18:00:00","next_utc":["2027-03-31T18:00:00Z","2027-04-30T18:00:00Z"]}

$ moonx nanami131/moonsystemd/cmd/main calendar --json 24:00
OnCalendar:1:1: value must be in 0..23
[2]

$ moonx nanami131/moonsystemd/cmd/main diff --format sarif old new
cli:1:1: diff --format must be json or text
[2]
```

## 查看多层覆盖

目录从左到右优先级递减。两个同名的 `20.conf` 只会选中一份。

```mooncram nanami131/moonsystemd
$ moonx nanami131/moonsystemd/cmd/main audit --layered examples/roots/etc examples/roots/run examples/roots/lib
worker.service  exposure_score=5.6/10
worker.service  apply examples/roots/run/service.d/10.conf
worker.service  apply examples/roots/etc/worker.service.d/20.conf
worker.service  skip examples/roots/lib/worker.service.d/20.conf
1 units, 0 errors, 0 warnings
```

## 同一时刻触发的两条日历规则

```mooncram nanami131/moonsystemd
$ moonx nanami131/moonsystemd/cmd/main timers --from 2027-01-04T08:59:59Z --iterations 4 examples/schedule
2027-01-04T09:00:00Z  cache.timer -> warm@cache.service  examples/schedule/cache.timer:3 (2 matches)
2027-01-04T09:00:00Z  report.timer -> report.service  examples/schedule/report.timer:2
2027-01-04T09:30:00Z  report.timer -> report.service  examples/schedule/report.timer:3
2027-01-04T10:00:00Z  cache.timer -> warm@cache.service  examples/schedule/cache.timer:3
cache.timer  non-calendar triggers omitted
```

## 两个入口能否同时监听

两个服务都能找到，冲突发生在激活服务之前。比较目录时可以直接定位把回环地址换成双栈通配的那一行。

```mooncram nanami131/moonsystemd
$ moonx nanami131/moonsystemd/cmd/main audit --fail-on warning examples/bind/before
console.service  exposure_score=6/10
shell@.service  exposure_score=6/10
console.socket -> console.service [exact]
shell.socket -> shell@.service [exact]
4 units, 0 errors, 0 warnings

$ moonx nanami131/moonsystemd/cmd/main diff --fail-on regression examples/bind/before examples/bind/after
modified shell.socket
  [Socket] BindIPv6Only: <absent> -> "both" @ examples/bind/after/shell.socket.d/60-public.conf:4
  [Socket] ListenStream: "[::1]:2222" @ examples/bind/before/shell.socket:2 -> "[::]:2222" @ examples/bind/after/shell.socket.d/60-public.conf:3
+ examples/bind/after/shell.socket.d/60-public.conf:3:1: error [socket-listen-conflict] console.socket ListenStream=127.0.0.1:2222 overlaps shell.socket ListenStream=[::]:2222. The IPv6 listener also binds IPv4. Separate the addresses or change BindIPv6Only=.
1 units changed, 1 new findings, 0 resolved
[1]

$ moonx nanami131/moonsystemd/cmd/main diff --format json --fail-on regression examples/bind/after examples/bind/before
{"changes":*,"introduced":*,"resolved":*"rule_id":"socket-listen-conflict",*,"regression":false} (glob)
```

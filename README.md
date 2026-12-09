# 通用后台框架

基于 Laravel 和 Vue 的后台项目模板。

本地安装并启动 lerd 后，在仓库根目录运行 `./lerd-init.sh`。脚本会就地初始化 Laravel 和数据库，并把 Vue 开发服务器启动在独立容器里。默认前端地址为 `https://web.admin-starter.test/`，后端域名为 `https://admin-starter.test/`（前端作为子域挂在后端站点组下）。本地初始账号和密码均为 `admin`。

- [项目说明](docs/README.md) · 管理员 API、权限、审计和本地开发
- [生产安装与账号恢复](docs/README.md#production-installation-and-administrator-recovery) · 初始化系统菜单、创建超管和重置密码
- [框架路线图](docs/ADMIN_FRAMEWORK_ROADMAP.md) · 当前能力、开发优先级和验收标准
- [菜单管理实施方案](docs/MENU_MANAGEMENT_PLAN.md) · 菜单、管理员认证和权限联动
- 前端模板说明 · [简体中文](docs/web/README.zh-CN.md) / [English](docs/web/README.md)
- 前端更新日志 · [简体中文](docs/web/CHANGELOG.zh-CN.md) / [English](docs/web/CHANGELOG.md)

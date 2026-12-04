# 用 Git 把「拾缀」发布到 GitHub

面向第一次用 Git 的流程，命令都在**工程根目录**（含 `build-profile.json5` 的那一层）执行。

## 0. 先装 Git

本机目前没有 `git` 命令。任选一种：

**方式 A：winget（推荐，Windows 10/11 自带）**

```powershell
winget install --id Git.Git -e --source winget
```

装完**新开一个终端**，`git --version` 能输出版本即可。

**方式 B：官网安装包**：<https://git-scm.com/download/win>，一路默认下一步。

**方式 C：GitHub Desktop**：<https://desktop.github.com/>，图形界面，自带 Git，适合完全不想碰命令行的人；
安装后 `File > Add local repository` 选工程目录，再 `Publish repository` 即可。

## 1. 配置身份（只需一次）

```powershell
git config --global user.name  "你的名字"
git config --global user.email "你的邮箱"
git config --global init.defaultBranch main
```

## 2. 在工程目录初始化仓库

```powershell
cd <解压后的工程根目录>      # 例如 C:\code\ShizhuiApp
git init -b main
git add .
git status                              # 重点检查：不要出现 .sign / build / oh_modules / .hvigor
git commit -m "chore: 初始化开源工程"
```

`git status` 里应该只有源码、README、docs、scripts、配置等。若看到 `.sign/`、`entry/build/`、
`oh_modules/`、`.idea/`、`local.properties`，说明 `.gitignore` 没生效或文件已被 `git add` 过：

```powershell
git rm -r --cached .sign entry\build oh_modules .idea local.properties
git commit -m "chore: 移除不应入库的文件"
```

> `.sign/` 里有证书路径和加密后的口令，**绝对不能**推到公开仓库。

## 3. 在 GitHub 建仓库

1. 打开 <https://github.com/new>
2. Repository name 建议 `shizhui` 或 `ShizhuiApp`
3. 选 **Public**（要开源的话），**不要**勾选 Add a README / .gitignore / license（本地已有，避免冲突）
4. Create repository，复制页面上的仓库地址

## 4. 关联远程并推送

```powershell
git remote add origin https://github.com/<你的用户名>/shizhui.git
git push -u origin main
```

第一次 push 会要求认证，三种方式任选：

- **浏览器登录（最省事）**：新版 Git 会弹窗让你在浏览器登录 GitHub，授权后自动完成
- **Personal Access Token**：GitHub → Settings → Developer settings → Personal access tokens →
  Fine-grained tokens，勾选目标仓库的 `Contents: Read and write`，push 时用户名填 GitHub 用户名、密码填 token
- **SSH**：`ssh-keygen -t ed25519 -C "你的邮箱"`，把 `~/.ssh/id_ed25519.pub` 贴到
  GitHub → Settings → SSH and GPG keys，然后把远程地址改成 `git@github.com:<用户名>/shizhui.git`

推送成功后刷新仓库页面即可看到代码。

## 5. 日常提交

```powershell
git status                 # 看改了什么
git diff                   # 看具体改动
git add <文件>             # 或 git add .
git commit -m "feat: 结果页支持片号切换"
git push
```

建议的提交信息前缀：`feat:` 新功能、`fix:` 修 bug、`docs:` 文档、`chore:` 杂项、`refactor:` 重构。

## 6. 常见问题

**push 报 `remote origin already exists`**

```powershell
git remote set-url origin https://github.com/<用户名>/shizhui.git
```

**push 报文件超过 100 MB**

大文件不要进仓库；本工程的 `piece.glb` 只有 47 KB，正常不会触发。真有大资源就用 GitHub Releases 或 Git LFS。

**中文文件名/Markdown 显示成乱码**

```powershell
git config --global core.quotepath false
```

**换行符警告（LF/CRLF）**

```powershell
git config --global core.autocrlf true
```

**Windows 凭据错乱 / 想换账号**

控制面板 → 凭据管理器 → Windows 凭据，删掉 `git:https://github.com` 后重试。

**误把 `.sign/` 提交了怎么办**

```powershell
git rm -r --cached .sign
git commit -m "chore: 移除签名材料"
git push
```

如果已经推到公开仓库，**立刻吊销/重新生成**对应证书与 Profile，并检查 Git 历史（`git log --all -- .sign`）。
历史里的内容不会因为一次删除就消失，必要时用 `git filter-repo` 重写历史。

## 7. 发布可安装的 HAP（可选）

仓库不提交 `*.hap`。想给别人一个能直接装的包：

1. 在 DevEco 里用**你自己的**签名执行 `Build > Build Hap(s)/APP(s)`，得到 `entry-default-signed.hap`
2. GitHub → Releases → Draft a new release，打 tag（如 `v0.1.0`），把 HAP 作为附件上传
3. 注意：HAP 使用你的调试证书，只适合演示/内测，正式分发应走华为应用市场或企业签名

# 打包与发布要求

本文件规定生成 HAP、校验产物和发布 GitHub Release 的强制要求。构建环境准备、安装到真机和本地联调步骤见 [工程构建说明](BUILD.md)，AGC 邀请测试的独立流程与材料见[邀请测试准备](INVITATION_TEST.md)；涉及打包或发版时，先读完本文件再动手。

违反本文件的后果不是构建失败，而是**发出一个能装、能开、但一点登录就报错的包**——0.4.0 与 0.4.3 就是这样发出去的，见第 6 节。

## 1. 构建环境

| 项 | 要求 |
|---|---|
| HarmonyOS SDK | 26.0.0，`DEVECO_SDK_HOME` 指向 DevEco Studio 的 `sdk` 目录 |
| JDK | 必须设置 `JAVA_HOME` 指向 DevEco Studio 自带的 `jbr`。打包阶段 `PackageHap` 调用 `java`，缺失时报 `Error Code: 00308018 Unknown Error / spawn java ENOENT`，编译阶段却已通过，容易误判 |
| Node | 20 或更高版本，`NODE_HOME` 指向安装目录 |
| 构建工具 | `hvigorw.bat`，随 DevEco Studio 安装在 `tools\hvigor\bin\` |
| 构建前 | 先 `clean`，避免沿用旧产物导致「改完没生效」或「验的其实是上一版」 |

```powershell
$env:NODE_HOME='C:\Program Files\nodejs'
$env:JAVA_HOME='D:\Program Files\Huawei\DevEco Studio\jbr'
$env:DEVECO_SDK_HOME='D:\Program Files\Huawei\DevEco Studio\sdk'
$env:PATH="$env:JAVA_HOME\bin;$env:NODE_HOME;$env:PATH"
$hvigor = 'D:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat'

Push-Location -LiteralPath '<仓库根>'
try {
    & $hvigor clean --no-daemon
    & $hvigor --mode module -p product=default -p buildMode=debug assembleHap --no-daemon
    if ($LASTEXITCODE -ne 0) { throw 'default HAP 构建失败' }
} finally { Pop-Location }
```

## 2. 密钥材料必须在构建工作树内

`entry/src/main/ets/oopz/OopzKeyMaterial.ets` 由 `.gitignore` 忽略，仓库里只有空模板 `OopzKeyMaterial.ets.example`。**每个新建的工作树、orca 工作区和临时克隆默认都是空配置**，编译照样通过，登录时才崩。

- 正式打包**只允许在已填好密钥材料的工作树**（目前是主工作树）执行。
- 需要在新工作树打包时，先从受控渠道取回该文件放到同一路径，再执行第 3 节校验。文件含客户端签名私钥与测试令牌，只走私下渠道传递，不进仓库、不进 PR、不贴群。
- 空配置的典型表现：点登录立刻报 `Cannot convert string to a BigInt, because not allow Infinity, decimal points, or exponents`，且服务端收不到登录请求（报错发生在 `rsaEncryptPassword` 阶段，早于所有网络请求）。

打包前必查（只输出长度，不打印密钥本体）：

```powershell
function Get-KeyValue([string]$file,[string]$name) {
    $line = (Get-Content -LiteralPath $file | Where-Object { $_ -match "const\s+$name\b" } | Select-Object -First 1)
    if (-not $line) { return '' }
    $v = $line.Substring($line.IndexOf('=')+1).Trim().TrimEnd(';').Trim()
    return $v.Trim("'").Trim('"')
}

$key = 'entry/src/main/ets/oopz/OopzKeyMaterial.ets'
$mod = Get-KeyValue $key 'OOPZ_PASSWORD_MODULUS_HEX'
$pem = Get-KeyValue $key 'OOPZ_SIGNING_KEY_PEM'

"modulus={0} (需为 512 的等长十六进制)" -f $mod.Length
"signingPem={0} (需 >1000，含 -----BEGIN)" -f $pem.Length
if ($mod.Length -eq 0 -or $pem.Length -eq 0) { throw '密钥材料为空，禁止打包' }
if ($mod -notmatch '^[0-9a-fA-F]+$' -or $mod.Length % 2 -ne 0) { throw '模数非法：含非十六进制字符或长度被截断' }
```

同时确认 `OOPZ_PASSWORD_KEY_BITS` 与 `OOPZ_SIGNING_KEY_BITS` 均为 `2048`，`OOPZ_API_BASE` 非空。只补模数不补其余字段，下一条报错会落在 `createAsyKeyGenerator('RSA0')` 或 `convertPemKey(null, '')`。

## 3. 产物断言：构建后、上传前

源文件检查只证明「这台机器配好了」，不证明「这个 HAP 里有」。以下两项都要过。

**3.1 版本与元数据**

```powershell
Add-Type -AssemblyName System.IO.Compression.FileSystem
$hap = 'entry/build/default/outputs/default/entry-default-unsigned.hap'
$zip = [IO.Compression.ZipFile]::OpenRead($hap)
$e = $zip.Entries | Where-Object FullName -eq 'module.json' | Select-Object -First 1
$r = New-Object IO.StreamReader($e.Open()); $j = $r.ReadToEnd() | ConvertFrom-Json; $r.Close(); $zip.Dispose()
"bundle={0} version={1} code={2}" -f $j.app.bundleName, $j.app.versionName, $j.app.versionCode
```

`versionName`、`versionCode` 必须与本次发版一致，`bundleName` 必须为 `com.leoneast.oopzhm`。这是 AGC 邀请测试及后续 HarmonyOS 发布使用的正式身份；`dev.oopzwebtest.voice` 仅属于旧开发版，不能用于新身份提审。

**3.2 字节码内含密钥材料**

解包 `ets/modules.abc`，确认能检出密码模数前 16 位。这是唯一能证明密钥真的进了产物的检查：

```powershell
$mod = Get-KeyValue $key 'OOPZ_PASSWORD_MODULUS_HEX'
$probe = $mod.Substring(0,16)
$zip = [IO.Compression.ZipFile]::OpenRead($hap)
$hit = $false
foreach ($e in $zip.Entries) {
    if ($e.FullName -like '*.abc') {
        $ms = New-Object IO.MemoryStream; $s = $e.Open(); $s.CopyTo($ms); $s.Close()
        if ([Text.Encoding]::Latin1.GetString($ms.ToArray()).Contains($probe)) { $hit = $true }
    }
}
$zip.Dispose()
if (-not $hit) { throw "产物未包含密钥材料，禁止上传：$hap" }
```

**3.3 记录 SHA-256**

```powershell
(Get-FileHash -LiteralPath $hap -Algorithm SHA256).Hash.ToLower()
```

## 4. 发布流程

1. 从最新 `origin/main` 建 `feat/release-vX.Y.Z` 分支；`AppScope/app.json5` 递增 `versionCode`、更新 `versionName`。
2. `git diff --check origin/main...HEAD` 检查空白问题；按第 1 节构建。
3. 按第 3 节断言产物，把未签名 HAP 复制到 `work/release-vX.Y.Z/OopzHM-vX.Y.Z-arm64-unsigned.hap`，并写 `release-notes.md`。
4. PR 合入 `main`，确认合并提交的源树与本地构建的源树一致：`git diff <build-commit> <merge-commit> --name-status` 应为空。
5. 以合并提交打 tag 并创建 Release，附件只放**未签名** HAP；签名包绑定本机调试证书，只适用于已登记设备，不得公开。

```powershell
gh release create vX.Y.Z '<路径>\OopzHM-vX.Y.Z-arm64-unsigned.hap' `
  -R real-LEONEAST/OopzHM --target <merge-sha> `
  --title 'OopzHM vX.Y.Z' --notes-file '<路径>\release-notes.md' --latest
```

6. 上传后复核远端记录的 digest 与本地 SHA-256 一致，不一致立即重新上传：

```powershell
gh api repos/real-LEONEAST/OopzHM/releases/tags/vX.Y.Z --jq '.assets[] | {name, size, digest}'
```

7. 真机登录验收：签名安装后确认手机号 + 密码登录成功、日志出现 `login http=200` 并能进房。公开包历次事故都出在这一步没做过。

## 5. 公开包是否携带密钥

公开 HAP 内置客户端密码模数与签名私钥，等于对公众分发这份客户端材料；官方客户端本身也内置同一套材料。既然选择这样做，就必须遵守第 2、3 节，**不允许再发出空配置包**。若日后改为不带密钥发布，则必须同时满足：Release 说明中明确「原生登录不可用，请使用网页登录」，且应用内不再向用户暴露注定失败的原生登录入口。

## 6. 事故记录

| 版本 | 资产 SHA-256 | 状态 |
|---|---|---|
| v0.4.0 | `0323216d4d73dcb6…` | 空密钥，22 次下载，原生登录不可用 |
| v0.4.3 | `46630cdc6eab920f…` | 空密钥，47 次下载，原生登录不可用 |
| v0.4.4 | `3e52e37305f04762…` | 带密钥基线，`ets/modules.abc` 已断言含模数与签名私钥 |

根因：0.4.3 的打包任务书写明「沿用本工作树的已验证公开模板、占位材料」，产物证据里也记录了 `usedPlaceholderMaterial: true`。流程本身允许空配置，且没有任何产物级断言拦它。

## 7. 待补的自动化

当前第 2、3 节靠人工执行。计划补齐，落地后本文件同步更新：

- `scripts/preflight-key.ps1`：按「私有包禁止空配置 / 公开包显式声明降级」分档，接在构建前。
- `scripts/verify-release-hap.ps1`：第 3.2、3.3 节的脚本化版本，接在 `gh release upload` / `gh release create` 之前。

## 8. 发布前检查清单

- [ ] 构建工作树的 `OopzKeyMaterial.ets` 非空，模数为偶数长度纯十六进制
- [ ] `JAVA_HOME`、`DEVECO_SDK_HOME`、`NODE_HOME` 已设置，构建前执行过 `clean`
- [ ] `app.json5` 的 `versionCode` 与 `versionName` 已递增
- [ ] 产物 `module.json` 版本、bundle 核对通过
- [ ] 产物 `ets/modules.abc` 检出密码模数
- [ ] PR 已合并，`git diff <build-commit> <merge-commit>` 为空
- [ ] Release 只上传未签名 HAP，且 digest 与本地 SHA-256 一致
- [ ] 真机手机号 + 密码登录验收通过

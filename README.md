# grpc_devtools_logger

ดู gRPC call ทุกตัวของแอพ Flutter ในแท็บของตัวเองใน **Flutter DevTools**
ใช้ได้ทั้ง Android Studio, VS Code และ DevTools บน browser

แต่ละ call แสดง:
- method, ประเภท (unary / stream), สถานะ, เวลาเริ่ม, ระยะเวลา, timeout
- request และ response เป็น JSON (proto3) รวมถึงทุก message ของ stream
- request metadata, response headers และ trailers
- error code / code name / message ของ `GrpcError`
- ปุ่ม **Copy as grpcurl** สำหรับยิงซ้ำจาก terminal

หน้าตาคล้ายแท็บ Network: ตาราง call (Method / Status / Type / Duration / Time) เรียงเก่า→ใหม่
เลื่อนตาม call ใหม่อัตโนมัติ กด ↑/↓ เปลี่ยน call ได้ ด้านขวามีแท็บ Headers / Request / Response
JSON สลับดูแบบ **Pretty** (tree พับ/กางได้ มีสี) หรือ **Raw** (บรรทัดเดียว) ได้ พร้อมปุ่ม copy

มีช่องค้นหา ตัวกรอง (All / Errors / Pending) ปุ่ม Pause, Clear และ Reload
call ที่เกิดก่อนเปิด DevTools ยังดูได้ เพราะแอพเก็บไว้ในหน่วยความจำ (ค่าเริ่มต้น 300 call ล่าสุด)

## โครงสร้าง

```
grpc_devtools_logger/
  packages/
    grpc_devtools_logger/            ← package ที่แอพใส่ใน pubspec
      lib/
        grpc_devtools_logger.dart    ← export DevToolsLoggingInterceptor
        protocol.dart                ← model ที่ใช้ร่วมกับ extension (ไม่มี dart:io)
        src/interceptor.dart
        src/call_store.dart
      extension/devtools/
        config.yaml
        build/                       ← ไฟล์ที่ build แล้ว (สร้างด้วย script, ต้อง commit)
    grpc_devtools_logger_extension/  ← source ของหน้าจอ extension (Flutter web)
  tool/build_extension.sh
  devtools_options.yaml.example
```

## วิธีทำงาน

```
แอพ (debug) ── DevToolsLoggingInterceptor
   │  postEvent('grpc_devtools_logger:call', ...)   ← รวมการอัปเดตทุก 50ms, ส่งเฉพาะ message ใหม่
   │  registerExtension('ext.grpc_devtools_logger.getCalls')  ← ให้ดึงย้อนหลัง
   │  registerExtension('ext.grpc_devtools_logger.ping')      ← extension ping ทุก 15s
   ▼
Dart VM Service
   ▼
DevTools ── แท็บ grpc_devtools_logger (Flutter web ใน iframe)
```

แอพจะส่ง event เฉพาะตอนที่แท็บ extension เปิดอยู่ (ping ภายใน 75 วินาทีล่าสุด)
ถ้าไม่ได้เปิด จะเก็บ call ไว้ใน buffer อย่างเดียว แล้วส่งทั้งหมดตอนเปิดแท็บ

ไม่ต้องเปิด port, ไม่ต้อง `adb reverse` และไม่ต้องติดตั้งอะไรเพิ่มใน IDE

---

## 1. Build extension (คนดูแล package ทำครั้งเดียวต่อเวอร์ชัน)

ต้องมี Flutter SDK

```sh
./tool/build_extension.sh
```

script จะ `flutter pub get`, build Flutter web app, copy ไปไว้ที่
`packages/grpc_devtools_logger/extension/devtools/build/` แล้วรัน `validate` ให้

จากนั้น **commit โฟลเดอร์ `extension/devtools/build/`** ด้วย
เพราะไฟล์ที่ build แล้วต้องอยู่ใน package ที่ publish ขึ้น pub.dev
(`.gitignore` ตั้งไว้ไม่ให้ ignore โฟลเดอร์นี้แล้ว) แล้วติด tag เช่น `v0.1.0`

> แก้โค้ดใน `grpc_devtools_logger_extension` ทุกครั้ง ต้องรัน script นี้ใหม่และ commit ผลลัพธ์

### Publish ขึ้น pub.dev

1. เพิ่ม `version` ใน `pubspec.yaml` และ `extension/devtools/config.yaml` ให้ตรงกัน แล้วเขียน `CHANGELOG.md`
2. รัน `./tool/build_extension.sh`, commit และติด tag
3. ตรวจแล้วค่อย publish:

```sh
cd packages/grpc_devtools_logger
dart pub publish --dry-run
dart pub publish
```

> เวอร์ชันที่ publish แล้วลบไม่ได้ (retract ได้ภายใน 7 วัน) และใช้เลขเวอร์ชันเดิมซ้ำไม่ได้

## 2. ใส่ในแอพ

`pubspec.yaml` ของแอพ (เป็น `dependencies` ปกติ ไม่ใช่ dev เพราะ interceptor ถูกใช้ในโค้ดแอพ):

```yaml
dependencies:
  grpc_devtools_logger: ^0.2.0
```

ระหว่างพัฒนา package เองใช้ `path: ../grpc_devtools_logger/packages/grpc_devtools_logger` แทนได้

ใส่ interceptor ให้ทุก client:

```dart
import 'package:grpc_devtools_logger/grpc_devtools_logger.dart';

final logger = DevToolsLoggingInterceptor();

final greeter = GreeterClient(channel, interceptors: [logger]);
final orders  = OrderServiceClient(channel, interceptors: [logger]);
```

ใน release build interceptor จะปิดตัวเองอัตโนมัติ (ส่ง call ผ่านไปตรงๆ ไม่มีงานเพิ่ม)

### ตัวเลือก

| พารามิเตอร์ | ค่าเริ่มต้น | ความหมาย |
|---|---|---|
| `enabled` | `true` ยกเว้น release | เปิด/ปิด logging |
| `redactedMetadataKeys` | `{'authorization', 'cookie'}` | key ของ metadata ที่จะแสดงเป็น `***` (ไม่สนตัวพิมพ์ใหญ่เล็ก) |
| `redactedBodyKeys` | ว่าง | ชื่อ field ใน body ที่จะแสดงเป็น `***` ทั้ง request และ response ทุกชั้น (ไม่สนตัวพิมพ์และ `_`) |
| `redactedRequestBodyKeys` | ว่าง | เหมือนกัน แต่เฉพาะ request เช่น `code` ที่เป็น OTP |
| `responseError` | ไม่มี | ฟังก์ชันบอกว่า response ไหนเป็น error ทั้งที่ gRPC status เป็น OK |
| `maxBodyLength` | `32 * 1024` | ตัด body ของแต่ละ message ที่ยาวเกินนี้ |
| `maxMessagesPerCall` | `50` | เก็บกี่ message ล่าสุดต่อ call (สำหรับ stream) |
| `typeRegistry` | ว่าง | ใส่ `TypeRegistry([...])` ถ้า message มี field แบบ `google.protobuf.Any` |

จำนวน call ที่เก็บไว้ในแอพ: `GrpcCallStore.instance.maxCalls = 500;`

## ใช้แบบ local โดยไม่ต้อง push

ใช้ตอนที่อยากลองโค้ดที่ยังไม่ได้ publish ขึ้น pub.dev: แต่ละคนเปิดใช้บนเครื่องตัวเอง
โดยไม่มีอะไรใน `pubspec.yaml` / `pubspec.lock` ที่ต้อง commit

**ครั้งเดียวต่อแอพ (commit เข้า repo แอพได้เลย ไม่มี dependency กับ package นี้):**

1. ไฟล์ `lib/grpc_local_interceptors.dart` (stub ที่คืนค่าว่าง):
   ```dart
   import 'package:grpc/grpc.dart';

   List<ClientInterceptor> localDebugInterceptors() => const [];
   ```
2. ต่อท้าย list interceptors ของแอพ:
   ```dart
   if (kDebugMode) ...localDebugInterceptors(),
   ```
3. (แนะนำ) `devtools_options.yaml` ใส่ `- grpc_devtools_logger: true`
   ไม่มีผลกับคนที่ไม่ได้เปิดใช้

**แต่ละคนบนเครื่องตัวเอง:**

```sh
# วาง repo นี้ไว้ที่ไหนก็ได้ แล้ว
/path/to/grpc_devtools_logger/tool/local_link.sh enable  /path/to/app
/path/to/grpc_devtools_logger/tool/local_link.sh status  /path/to/app
/path/to/grpc_devtools_logger/tool/local_link.sh disable /path/to/app
```

`enable` จะ:
- สร้าง `pubspec_overrides.yaml` (ใส่ใน `.git/info/exclude` ให้ git มองไม่เห็น)
  และ copy `dependency_overrides` เดิมของแอพมาด้วย เพราะไฟล์นี้ **แทนที่** ของเดิมทั้งก้อน
- เปลี่ยน `lib/grpc_local_interceptors.dart` เป็นเวอร์ชันที่คืน `DevToolsLoggingInterceptor()`
- ตั้ง `git update-index --skip-worktree` ให้ไฟล์นั้นกับ `pubspec.lock`
  การเปลี่ยนแปลงบนเครื่องจึงไม่ขึ้นใน `git status` และไม่ถูก commit
- รัน `flutter pub get`

จากนั้นรันแอพแบบ debug ตามปกติ (launch config เดิม) แล้วเปิดแท็บใน DevTools

ข้อควรรู้:
- ถ้า `git pull` แล้วขึ้นว่า local changes would be overwritten (มีคนแก้ `pubspec.lock`):
  `disable` → `git pull` → `enable`
- ถ้าแอพแก้ `dependency_overrides` ใน `pubspec.yaml` ให้รัน `enable` ใหม่
  (`status` จะเตือน)
- ก่อนแก้ dependency ของแอพเอง (`flutter pub add` ฯลฯ) ให้ `disable` ก่อน
  ไม่อย่างนั้น `pubspec.lock` ที่เปลี่ยนจะถูกซ่อนจาก git

## 3. เปิดดู

1. รันแอพแบบ debug
2. เปิด DevTools
   - **Android Studio:** ปุ่ม Open Flutter DevTools ในแถบ Run/Debug
   - **VS Code:** Command Palette → *Flutter: Open DevTools*
3. ครั้งแรกจะมีถามให้เปิดใช้ extension `grpc_devtools_logger` หรือเปิดได้จากเมนู Extensions มุมขวาบน
4. เข้าแท็บ **grpc_devtools_logger**

ค่าเปิด/ปิด extension ถูกเก็บใน `devtools_options.yaml` ที่ root ของแอพ
**commit ไฟล์นี้** แล้วทุกคนในทีมจะได้ใช้ทันทีโดยไม่ต้องกดเปิดเอง
(ดูตัวอย่างใน `devtools_options.yaml.example`)

---

## พัฒนาหน้าจอ extension ต่อ

ใช้ simulated DevTools environment ซึ่ง hot reload ได้ ไม่ต้อง build/copy ทุกรอบ:

```sh
cd packages/grpc_devtools_logger_extension
flutter run -d chrome --dart-define=use_simulated_environment=true
```

แล้วรันแอพทดสอบ (ที่ใช้ interceptor) อีกตัว copy VM service URI จาก console ของแอพนั้น
มาวางในช่องด้านบนของหน้า simulated environment

เมื่อพอใจแล้วรัน `./tool/build_extension.sh` และ commit

## ข้อจำกัดที่ควรรู้

- **metadata จาก `metadataProviders`** (เช่น token ที่ provider เติมให้ตอนส่ง) จะไม่ปรากฏ
  เพราะ interceptor เห็นแค่ `CallOptions.metadata` ก่อน provider ทำงาน
- ต้องสร้าง interceptor บน **main isolate** (กรณีปกติ) ไม่อย่างนั้นปุ่ม Reload จะดึงย้อนหลังไม่ได้
  แต่ call ใหม่ยังขึ้นตามปกติ
- ถ้าแอพหยุดอยู่ที่ breakpoint จะดึงย้อนหลังไม่ได้จนกว่าจะ resume
- หลัง hot restart แอพเริ่มนับใหม่ แต่ call เก่ายังค้างอยู่ในแท็บ ใช้ปุ่ม Clear ได้
- stream ที่ส่ง message ถี่มากๆ จะส่ง event ไป DevTools ทุก message ถ้ารู้สึกหน่วง
  ให้ลด `maxMessagesPerCall` หรือ `maxBodyLength`
- เวอร์ชันของ `devtools_extensions` / `devtools_app_shared` ใน extension ตั้งเป็น `any`
  เพื่อให้ pub เลือกเวอร์ชันที่เข้ากับ Flutter SDK ของทีมเอง หลัง `pub get` ครั้งแรกให้ commit
  `pubspec.lock` ของ extension ไว้

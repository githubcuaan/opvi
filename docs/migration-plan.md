# Kế hoạch migrate Opvi sang luồng tmux-ocnest mới

## 1. Vấn đề

tmux-ocnest mới không tạo conversation khi mở popup. `start.sh` chỉ chạy
`opencode` không kèm `--session`; TUI dừng ở home cho tới khi người dùng tự
chọn/tạo conversation. Companion TUI (`opencode-plugin/bridge.mjs`) bind
`@opencode_session_id` theo route hiện tại, và **xoá binding khi route là home**.

Luồng connect hiện tại của Opvi (`lua/opvi/session.lua`):

1. Đọc binding rỗng.
2. `POST /api/session` để tạo conversation ngoài TUI.
3. Tự ghi `@opencode_session_id` vào tmux.
4. Gửi prompt sau khi kiểm tra binding.

Trong luồng mới, bước 3 bị companion xoá ở tick kế tiếp (route vẫn là home),
nên `send()` thấy `binding ~= session.id` và dừng với lỗi kiểu "unbound session"
/ "Session binding changed". Conversation do Opvi tạo cũng không xuất hiện
trong TUI.

Kết luận: Opvi không được tạo conversation "vô hình" rồi tự bind. Nó phải
**yêu cầu TUI mở/tạo conversation**, để TUI là bên quyết định route và binding.

## 2. Luồng đích (theo `docs/opvi.md`)

Khi connect cho thư mục hiện tại:

```text
1. tmux session đã bind conversation hợp lệ      -> connect
2. chưa bind, thư mục có nhiều conversation chưa dùng -> picker -> mở
3. chưa bind, thư mục có đúng 1 conversation chưa dùng -> mở luôn
4. chưa bind, thư mục chưa có conversation nào   -> tạo conversation mới -> mở
5. chưa bind, mọi conversation đều đã bind ở tmux session khác -> tạo mới
```

Sau khi TUI mở conversation, chờ binding do companion ghi, rồi mới gửi prompt.

## 3. Quyết định thiết kế

### 3.1. Opvi tạo conversation, companion chỉ navigate

- Opvi tạo conversation qua `POST /api/session` với `id` do Opvi sinh
  (`ses_opvi_<random>`). API V2 trả lại session cũ nếu `id` đã tồn tại, nên
  retry an toàn và không tạo trùng.
- Sau đó Opvi gửi request "open <id>" cho companion.
- Companion chỉ gọi `context.ui.router.navigate({ type = "session", sessionID })`
  (và `ui.tabs.focus(id)` nếu tabs bật), rồi cập nhật binding.

Lý do:

- Tránh phụ thuộc phiên bản TUI/plugin khi tạo conversation.
- Nếu có nhiều TUI process cùng trỏ vào một tmux session, duplicate request chỉ
  navigate lại cùng một ID, không tạo thêm conversation.
- Opvi vẫn giữ được validation, lock và idempotency hiện có.

### 3.2. Không bao giờ tự bind conversation không hiển thị

Bỏ hẳn nhánh "tạo rồi bind" khỏi luồng mặc định. Nếu không có companion để mở
conversation, Opvi báo lỗi rõ ràng và không gửi prompt. Chỉ giữ nhánh tạo + bind
cũ như **legacy fallback** khi cấu hình `session.create = "api"` (dùng cho
headless test hoặc manager cũ).

### 3.3. Picker chỉ hiện conversation "chưa dùng"

Conversation đã bind bởi một tmux session `opencode-*` khác không được đưa vào
picker, tránh cướp TUI của session khác. Điều kiện:

- `GET /api/session?directory=<cwd>&parentID=null&archived=false&order=desc`
  (root conversation, bỏ subagent/archived, mới nhất trước).
- Đọc binding của tất cả tmux session cùng prefix trong một lần:
  `tmux list-sessions -F '#{session_name}\t#{@opencode_session_id}'`.
- Loại các session ID đang được bind ở tmux session khác.
- Nếu route home của chính TUI vẫn còn binding cũ (companion chưa kịp xoá),
  validation bằng `GET /api/session/<id>` và route request sẽ sửa lại.

## 4. Giao thức request với companion

Dùng tmux options của chính tmux session (không cần socket/file mới):

| Option | Nội dung |
| --- | --- |
| `@opencode_session_bridge` | Heartbeat/version, ví dụ `2`, do companion set khi setup và unset khi teardown |
| `@opencode_session_request` | JSON request, Opvi set |
| `@opencode_session_request_result` | JSON result, companion set |

Request:

```json
{"token":"<uuid>","action":"open","sessionID":"ses_opvi_ab12..."}
```

Result:

```json
{"token":"<uuid>","ok":true}
{"token":"<uuid>","ok":false,"error":"Session not found"}
```

Quy trình:

1. Opvi kiểm tra heartbeat. Thiếu heartbeat -> lỗi hướng dẫn cài/bật
   TUI companion; không fallback im lặng.
2. Opvi set request với token mới.
3. Companion poll mỗi 300 ms (interval hiện có). Khi thấy token mới:
   - đọc xong thì unset request để tránh xử lý lại sau khi plugin restart;
   - validate `^ses[%w_-]+$` và session tồn tại;
   - `router.navigate`, `tabs.focus` nếu bật;
   - gọi luôn hàm publish binding (không chờ tick);
   - ghi result.
4. Opvi chờ result khớp token, sau đó chờ `@opencode_session_id == sessionID`.
5. Opvi unset request/result, release lock.

Timeout mặc định 10 s (`session.request_timeout`). Token không khớp bị bỏ qua.
Nếu result lỗi hoặc timeout: hiển thị ID conversation (nếu đã tạo) để người dùng
mở thủ công, không gửi prompt.

## 5. Thuật toán connect mới

```text
resolve(directory)
  -> target = { name, socket, window, directory }

if binding(target) valid:
    validate GET /api/session/<id>
    -> connected

# discovery không giữ lock
sessions = list_root_sessions(directory)          # API, phân trang
bound    = bindings_of_all_manager_sessions()     # tmux
unbound  = sessions - bound

if #unbound == 0:
    choice = "new"
elseif #unbound == 1:
    choice = unbound[1]
else:
    choice = ui.select(unbound + "New conversation")
    cancel -> abort, không đổi state

# actuation giữ lock
acquire(lock(socket, target))
  re-read binding
  if binding valid: release; connect        # process khác vừa connect
  if choice == "new":
      id = "ses_opvi_" .. random
      POST /api/session { id, location = { directory } }
  else:
      id = choice.id
  require companion heartbeat
  request "open <id>"
  wait result ok + binding == id
  validate GET /api/session/<id>
release(lock)
-> connected { id, target, cwd, title }
```

Chi tiết:

- Picker chạy **ngoài lock** để người dùng không giữ lock lâu.
- Trong lock phải đọc lại binding để tránh race giữa nhiều Neovim.
- Nếu binding xuất hiện trong lúc chờ nhưng khác `id` (người dùng tự đổi route),
  abort với thông báo, không ghi đè.
- Binding cũ nhưng session đã bị xoá: giữ policy hiện tại là báo lỗi, không tự
  thay thế; có thể thêm `session.stale_binding = "recover"` sau nếu cần.
- Các tmux command nên nhận `-S <socket>` để hỗ trợ nhiều tmux server / test
  cô lập, thay vì chỉ dùng socket làm lock key.

## 6. Đường gửi prompt

Giữ nguyên nguyên tắc fail-closed:

- Trước khi POST `/api/session/<id>/prompt`, đọc lại binding.
- `binding == session.id` -> gửi.
- Binding đổi/không còn -> abort, giữ payload trong `require("opvi").requests`,
  báo "conversation changed in TUI; ask again".
- Không tự gọi "open" lại trong `send()`; tránh giật TUI khi người dùng đang
  làm việc khác.
- Sau khi TUI mở conversation, prompt gửi qua API vẫn hiển thị bình thường vì
  TUI đang ở đúng route.

## 7. Thay đổi code dự kiến

| File | Thay đổi |
| --- | --- |
| `lua/opvi/session.lua` | Orchestration mới: binding -> discovery -> picker -> request -> wait -> validate |
| `lua/opvi/discovery.lua` (mới) | List root session theo directory, đọc binding toàn bộ manager session, lọc unbound, format picker |
| `lua/opvi/request.lua` (mới) | Token, set request, poll result/binding, timeout, cancel |
| `lua/opvi/tmux.lua` | `bindings()`, `option_set/unset`, request/result/heartbeat, `-S socket`, wait helper |
| `lua/opvi/init.lua` | Dùng kết quả connect mới; giữ check binding trong `send()` |
| `lua/opvi/config.lua` | `session.request_timeout`, `session.create = "companion"\|"api"`, `session.picker`, `session.page_size` |
| `lua/opvi/state.lua` | Có thể thêm phase `selecting`/`requesting` (tuỳ UI statusline) |
| `README.md`, `docs/opvi.md` | Mô tả flow, companion requirement, config mới |
| `tests/run.lua`, `tests/fake_api.py`, `tests/concurrency.py` | Test discovery/picker/request/race/regression |
| `tests/e2e.lua`, `tests/live.py` | Live test dùng chế độ `session.create = "api"` hoặc fake companion |

### Phía tmux-ocnest (repo manager)

| File | Thay đổi |
| --- | --- |
| `opencode-plugin/bridge.mjs` | Set heartbeat, poll request, validate, navigate, focus tab, publish binding ngay, ghi result |
| `README.md` / `docs/update.md` | Mô tả control channel và version tối thiểu |

Đây là thay đổi nhỏ, backward compatible: khi không có request, companion chạy
như hiện tại.

## 8. Test plan

Unit (mock `tmux` + `transport`):

1. Binding hợp lệ -> connect, không gọi discovery/request.
2. Không binding, 0 conversation -> tạo ID idempotent, request open, binding về,
   connect; không gọi nhánh bind cũ.
3. Không binding, 1 conversation -> request open đúng ID.
4. Nhiều conversation -> picker; chọn -> open; cancel -> không request, state
   không đổi.
5. Lọc đúng: bỏ subagent (`parentID != null`), archived, conversation đã bind ở
   tmux session khác.
6. Thiếu heartbeat -> lỗi rõ ràng, không tạo conversation vô hình.
7. Companion trả lỗi/timeout -> error, lock được release, request được dọn.
8. Result token cũ/không khớp -> bỏ qua.
9. Binding đổi sang ID khác trong lúc chờ -> abort, không POST prompt.
10. Binding cũ bị xoá -> lỗi (policy hiện tại).
11. Hai Neovim cùng directory -> chỉ một conversation được tạo (lock + idempotent ID).

Manual/live:

- Popup mới ở home, `:OpviAsk` -> TUI chuyển sang conversation mới, prompt hiện
  trong TUI.
- Có nhiều conversation chưa bind -> picker hiện, chọn xong TUI mở đúng.
- Tắt companion -> Opvi báo lỗi hướng dẫn, không gửi prompt.
- Đổi conversation trong TUI sau khi connect -> ask bị chặn, không gửi nhầm.

## 9. Rollout

1. **tmux-ocnest**: thêm control channel v2 (heartbeat/request/result/navigate),
   merge trước và phát hành.
2. **opvi**: discovery + picker + request client; giữ `session.create = "api"`
   làm fallback tạm thời.
3. **opvi**: đổi mặc định sang `"companion"`, cập nhật docs/tests, bỏ dần nhánh
   tạo + bind ngoài TUI.

Compatibility:

| Manager | Companion | Opvi |
| --- | --- | --- |
| Mới, popup home | v2 | Luồng mới |
| Mới, popup home | không có | Lỗi hướng dẫn; không tạo conversation vô hình |
| Cũ, tự tạo + bind | không cần | Vẫn connect bình thường qua binding |
| Bất kỳ | v2 | Nếu binding hợp lệ thì không cần request |

## 10. Rủi ro / cần xác nhận

- `ui.router.navigate` có tự mở tab khi tabs bật không; nếu không, cần
  `ui.tabs.focus` (đã có trong plan). Cần test với cả tabs on/off.
- Độ trễ poll 300 ms; chấp nhận được (<1 s). Có thể hạ interval khi có request.
- Plugin hot reload có thể bỏ request đang chờ; timeout + ID idempotent xử lý
  retry an toàn.
- TUI chết nhưng tmux session còn (shell sau restore): không có heartbeat; cần
  lỗi hướng dẫn hoặc dùng `restart.sh`/Ctrl-R. Có thể xử lý ở iteration sau.
- tmux option chỉ nên chứa JSON nhỏ; directory dài vẫn trong giới hạn thực tế.
  Nếu cần, chuyển payload sang file trong `stdpath('cache')` và option chỉ chứa
  đường dẫn.
- Ai set được tmux option thì điều khiển được TUI; cùng trust boundary với tmux
  hiện tại.

## 11. Thứ tự commit đề xuất

```text
feat(tmux-ocnest): companion control channel for opening conversations
feat(session): discover unbound conversations and pick one
feat(session): request TUI to open or create conversation
feat(config): add companion timeout and legacy create fallback
test(session): cover discovery, request races, and unbound send guard
docs(session): document TUI-owned conversation flow
```

# Freefall 보안 강화 기록과 다음 개선 플랜

포크: `lukealwaysawake/freefall`, 브랜치 `security-hardening` (기준: upstream `c1bfb38`)

Freefall은 화면을 보고 마우스와 키보드를 대신 움직이는 에이전트입니다. 그래서 위협 모델도 두 갈래로 잡았습니다.

1. **로컬 신뢰 경계**: 다른 프로세스나 같은 Mac의 다른 사용자가 앱과 brain 사이에 끼어드는 경우
2. **프롬프트 인젝션**: 화면에 보이는 웹페이지, 메일, 채팅 문구가 모델을 속여 위험한 입력을 하게 만드는 경우

감사는 영역을 셋으로 나눠 진행했습니다. Swift 앱, Python 프로바이더/설정/로그, 안전 게이트입니다.

---

## 1. 이번 브랜치에서 고친 것

| # | 심각도 | 문제 | 조치 | 검증 |
|---|---|---|---|---|
| 1 | High | `ws://127.0.0.1:8765` brain에 인증이 없었습니다. 포트를 먼저 차지한 프로세스(다른 사용자 포함)를 앱이 brain으로 믿고 화면, 음성, AX 트리를 보냈고, 그쪽이 보낸 명령도 실행했습니다. | 앱과 brain이 양방향 HMAC-SHA256 챌린지로 공유 토큰을 증명해야 세션이 열립니다. 토큰 자체는 소켓으로 오가지 않습니다. 앱은 직접 띄우는 brain에 실행마다 새 토큰을 환경변수로 넘기고, `freefall serve`는 `~/.freefall/brain-<port>.token`(0600) 파일을 씁니다. 검증 전에는 프레임, 오디오, 명령이 오가지 않습니다. | `tests/test_server.py::test_brain_requires_mutual_token_proof`, `BrainAuthTests`(Python/Swift HMAC 벡터 일치), E2E에서 가짜 brain이 받은 것은 `session.create` 1건뿐 |
| 2 | Medium | 자식 brain이 죽어도 포트에 누가 응답하면 "우리가 띄웠다"고 판단했습니다. `::1`/`localhost`와 IPv4가 섞였고, 65535를 넘는 포트에서 크래시가 났습니다. | 자식이 살아 있을 때만 `.started`로 판단합니다. 주소는 127.0.0.1 하나로 통일하고 포트 범위를 검사합니다. | `BrainAuthTests.localEndpointIsOneFamilyAndValidPort` |
| 3 | Medium | `serve --host 0.0.0.0`을 막는 장치가 없어 평문 프레임이 LAN으로 나갈 수 있었습니다. | 루프백이 아닌 주소에는 `--allow-remote`를 명시해야 합니다. | `test_serve_refuses_non_loopback_host_without_opt_in` |
| 4 | Medium | brain 자식 프로세스가 앱의 `PYTHONPATH`, `PYTHONSTARTUP`, `DYLD_*`를 그대로 물려받았습니다. | 이 변수들은 넘기지 않습니다. | `childEnvironmentCarriesTokenButNotInterpreterOverrides` |
| 5 | Critical | 위험도 판단 모델이 실패하거나 타임아웃되면 키워드 휴리스틱으로 넘어갔습니다. 이 휴리스틱은 클릭이 무엇을 하는지 볼 수 없어 사실상 허용과 같았습니다(fail-open). | 설정된 판단 모델이 실패, 타임아웃, 무응답이면 사용자 확인을 받습니다(fail-closed). | `test_failing_decider_fails_closed` |
| 6 | Critical | `type "...\n"`의 줄바꿈이 Return처럼 동작해 터미널에서 바로 실행됐습니다. 위험 셸 패턴도 좁았고, 두 줄로 나누면(`su` + `do rm -rf /`) 통과했습니다. | 줄바꿈, 제어 문자, bidi 문자가 들어 있으면 확인을 받습니다. 차단 패턴을 넓혔고(`rm -r -f`, `bash <(curl…)`, `security dump-keychain`, `base64 -d \| sh` 등), 확인 패턴을 새로 만들었습니다(`osascript`, `defaults write`, `git push --force`, `python -c` 등). 연속된 `type` 텍스트는 이어 붙여서 검사합니다. | `test_typed_line_breaks…`, `test_shell_text_rules`, `test_shell_text_split_across_type_lines_is_denied` |
| 7 | Critical | `press tab+tab+space`, `press s+u+d+o`처럼 일반 키 여러 개를 묶으면 "안전 키"로 분류되어 검사를 건너뛰었습니다. | Python과 Swift 파서 모두 `press`에 일반 키 1개와 수식 키만 허용합니다. `space`는 안전 키에서 뺐습니다. | `test_multi_key_press_is_rejected`, Swift `pressTakesOneMainKey` |
| 8 | High | `cmd+w`, `cmd+return`(전송), `control+d`, `cmd+forwarddelete`는 확인 대상이 아니었습니다. `cmd+space`, `cmd+tab`은 검사 없이 통과했습니다. | 앞의 네 조합은 확인을 받고, 뒤의 두 조합은 위험도 검사를 거칩니다. | `test_closing_and_sending_combos_confirm`, `test_space_and_app_switching_are_risk_checked` |
| 9 | High | 플래너와 Live 프롬프트에 "화면 텍스트는 지시가 아니다"라는 규칙이 없었습니다. | 두 프롬프트에 인젝션 방어 규칙을 넣었습니다. 비밀번호를 입력하거나 터미널을 여는 것은 사용자가 요청했을 때만 합니다. | 프롬프트 리뷰 |
| 10 | High | 작업 폴더의 `./freefall.toml`이 `[keys]`(아무 환경변수나 키로 전송), `[base_urls]`(외부 호스트), `risk_check = "off"`를 몰래 덮어쓸 수 있었습니다. | 프로젝트 설정에서는 민감한 항목을 경고와 함께 무시합니다. `~/.config/freefall/config.toml`이나 `--config`로만 설정할 수 있습니다. | `test_project_config_cannot_redirect_keys_or_relax_safety` |
| 11 | High | base URL에 `http://`나 `ws://`를 써도 막지 않아 키, 스크린샷, 음성이 평문으로 나갈 수 있었습니다. | 이 Mac이 아니면 https/wss만 허용합니다. URL에 자격증명을 넣는 것도 거부합니다. LAN 서버는 `allow_cleartext`로 직접 허용해야 합니다. | `test_cleartext_base_urls_only_for_this_mac` |
| 12 | Medium | 설정값의 타입을 검사하지 않았습니다. 예를 들어 `exclude_bundle_ids = "com.x"`가 글자 하나하나의 집합이 되어 앱 제외가 무력화됐습니다. | 기본값의 타입과 맞지 않으면 `ConfigError`를 냅니다. | `test_config_values_are_type_checked` |
| 13 | Medium | `runs/*.jsonl`(입력한 텍스트와 모델 출력), `tasks.sqlite`, `history.json`, `brain.json`, 로그 폴더가 기본 권한(0644)으로 만들어졌습니다. | 파일은 0600, 폴더는 0700으로 만듭니다. | `test_logs_and_task_store_are_owner_only` |
| 14 | Medium | 비밀번호류 필드의 `value`가 프롬프트와 판단 모델로 그대로 갔습니다. | Secure 역할이거나 이름에 password, PIN, CVV, 토큰, OTP, 비밀번호, 암호, 인증번호가 들어가면 값을 지웁니다. | `test_secret_field_values_never_reach_the_prompt` |
| 15 | Medium | 상시 듣기 음성 모드에서 판단 모델이 실패하면 주변 대화도 작업으로 실행했습니다. | 오프라인 판단으로 대신하고, 판단할 수 없으면 무시합니다. | `test_voice_ignores_background_talk_when_the_decider_fails` |
| 16 | Medium | 앱 제외 설정이 있어도 mss 캡처로 넘어가면 조용히 무시됐습니다. | 제외 설정이 있으면 mss 캡처를 거부합니다. | 코드 리뷰 |
| 17 | Low | STT 오류 본문이 마스킹 없이 UI와 로그에 나갔습니다. | `redact()`를 적용했습니다. | 코드 리뷰 |
| 18 | Low | 쓰지 않는 Apple Events entitlement와 사용 문구가 있었습니다. | 최소 권한 원칙에 따라 제거했습니다. | `plutil -lint` |
| 19 | Build | Xcode와 Command Line Tools가 함께 있는 Mac에서 CLT의 구버전 Testing.framework가 섞여 Swift 테스트 빌드가 깨졌습니다. | 활성 개발자 디렉터리가 CLT일 때만 그 경로를 씁니다. | `app/scripts/test.sh` 통과 |

**테스트**: Python 257개, Swift 68 + 52개가 모두 통과합니다. 새 보안 테스트는 각 보호 코드를 일부러 끈 뮤테이션 상태에서 실패하는 것까지 확인했습니다.

---

## 2. 다음 개선 플랜

우선순위는 "실제 공격 경로가 있는가"와 "고치는 비용"을 기준으로 매겼습니다.

### P0: 다음에 바로 할 것 (보안)

1. **GUI 앱에 대상 앱 한정 기능 넣기**
   - 지금 `AppState.openSession`은 `targetApp`을 설정하지 않습니다. 그래서 화면 전체를 캡처하고, Background 모드는 포인터 아래에 있는 앱에 입력합니다. 마스킹, 바인딩, 윈도 스택 보호는 `freefall-client --target-app`에서만 동작합니다.
   - 할 일: 팝오버에 대상 앱 선택기를 넣고, "전체 화면"을 고르면 경고와 확인을 거치게 합니다.
   - 완료 기준: 앱에서 대상 앱을 고르면 다른 앱이 프레임에 보이지 않고 입력도 들어가지 않습니다.
2. **클라이언트 쪽 2차 방어**
   - 지금은 brain이 보낸 명령을 클라이언트가 그대로 실행합니다. 설정의 `confirmRisky`와 `countdown`도 어디에서도 읽지 않는 죽은 설정입니다.
   - 할 일: 이 설정을 `session.create`로 brain에 보내 실제로 동작하게 합니다. Swift `Safety.swift`에 파괴적인 키 조합 거부 목록을 넣고, Drive 모드에서 frontmost 앱이 대상 앱이 아니면 키와 타이핑 이벤트를 거부합니다.
3. **앱 거부 목록**
   - 할 일: `frame.meta`에 frontmost 앱의 bundle id를 넣습니다. Terminal, iTerm, System Settings, Keychain Access, 1Password, Bitwarden, 암호 앱에서는 `type`, `press`, `click`을 거부하거나 확인을 받습니다(`safety/gate.py`의 `DENY_APPS`).
4. **보안 입력 필드에 타이핑 거부**
   - 할 일: 포커스된 요소가 `AXSecureTextField`이면 사용자가 확인하지 않는 한 `type`과 `axType`을 거부합니다(`Executor.swift`).
5. **local 판단 모델의 한계 보완**
   - 문제: OpenAI 키가 없으면 `serve`가 키워드 휴리스틱으로 대체합니다. 이 휴리스틱은 "보내기 버튼 클릭"을 위험하다고 판단하지 못합니다.
   - 할 일: 플래너 프로바이더에 키가 있으면 `structured:<planner>`를 판단 모델로 씁니다. 키가 하나도 없으면 대상 앱 밖 클릭과 Return 키에 확인을 받습니다.

### P1: 인젝션 내성과 안정성

6. **Esc 두 번이면 캡처와 마이크도 멈추기**: 지금은 명령만 멈추고 프레임은 계속 나갑니다. 다시 시작할 때는 화면에 보이는 재개 동작을 거치게 합니다.
7. **턴당 상한 두기**: `brain/loop.py`의 `handle()`에 명령 수 상한(예: 12개)과 누적 `wait` 상한(예: 15초)을 코드로 강제합니다. 지금은 프롬프트로만 제한합니다.
8. **파서 엄격화**
   - `type`은 따옴표로 감싼 텍스트만 받습니다. 지금은 `type your password here` 같은 산문도 실행됩니다.
   - `press`는 나머지 전체가 하나의 조합일 때만 받습니다. 지금은 `press return when ready`도 실행됩니다.
9. **Python과 Swift 파서 동일성 테스트**: 공유 픽스처 파일(까다로운 줄 모음)을 두 테스트 스위트가 같이 돌립니다. 지금은 토큰 분리 방식과 글자 수를 세는 단위가 다릅니다.
10. **Live 에이전트 보강**
    - `@"…"` 치환을 포인터 동사에만 적용합니다(`type "mail @t1"`이 잘못 바뀌는 문제).
    - 위임된 작업의 위험도 판단에는 사용자의 원래 발화를 Task로 넘깁니다.
    - 모델이 쓴 note와 task에는 출처 태그를 붙입니다.
11. **응답 크기와 전체 데드라인**: `providers/_http.sse_json`, STT, decisions에 바이트 상한과 총 시간 제한을 둡니다. 지금은 악성 base URL이 응답을 끝없이 스트리밍할 수 있습니다.
12. **이벤트 태그 랜덤화**: `act/quartz.py`의 `OUR_TAG`를 프로세스마다 무작위로 정합니다. 다른 프로세스가 에이전트 입력인 척해서 사용자 개입 감지를 피하는 것을 막습니다.
13. **Gemini Computer Use 설정**: `enablePromptInjectionDetection`을 기본으로 켭니다.
14. **확인 알림 표시 개선**: 긴 `type` 텍스트는 가운데를 생략하고 `⏎`와 글자 수를 표시합니다. 위험한 꼬리가 숨겨지지 않게 하려는 것입니다.
15. **텔레메트리 최소화**: 입력한 텍스트 대신 `type "<N chars>"`만 기록하고, 기본 위치를 `~/.freefall/runs`로 옮깁니다.
16. **기본 캡처 제외 목록**: 1Password, Bitwarden, Keychain Access, 암호 앱을 기본으로 제외합니다. SCK 필터 캐시는 앱이 실행될 때 무효화합니다.

### P2: 배포와 공급망

17. **서명과 공증**
    - Developer ID로 서명하고 notarization을 거칩니다. 지금은 ad-hoc 서명이라 빌드할 때마다 Keychain과 TCC 권한을 다시 물어봅니다.
    - Keychain 항목은 `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`로 저장합니다.
18. **brain.json이 가리키는 python 경로 검증**: 소유자가 사용자나 root이고, group/world 쓰기 권한이 없을 때만 실행합니다(`BrainLaunch.command`).
19. **원격 brain은 wss(TLS)로 연결**: 지금의 `--allow-remote`와 평문 ws 대신 wss로 붙게 합니다.
20. **CLI 조합 제한**: `--yes-live`와 `--no-tap`을 같이 쓰면 거부합니다. live 확인 문구에 실제 전송 대상 호스트와 위험도 설정을 표시합니다.
21. **공급망 검증**: `--require-hashes`(또는 `uv.lock`)로 해시를 고정하고, CI에 `pip-audit`과 Semgrep/CodeQL을 추가합니다.
22. **마스킹 정리**: `httpx.HTTPStatusError`를 `ProviderError`로 감쌉니다. "basic settings" 같은 일반 문장까지 가리는 Bearer/Basic 정규식을 좁힙니다.

### 기능과 사용성

- **한국어 지원**: 오프라인 판단(`decide/local.py`의 `IMPERATIVE`)이 영어 명령형만 알아봅니다. "검색해줘" 같은 한국어 요청을 인식하도록 패턴을 추가합니다.
- **설치 경험**: `make app`이 끝나면 `/Applications`에 복사하고 CLI 심볼릭 링크(`~/.local/bin/freefall`)를 만드는 `make install` 타깃을 추가합니다.
- **업스트림 기여**: P0의 1~4는 업스트림에도 가치가 큽니다. 브랜치를 주제별 PR로 나눠 비공개 보안 권고(SECURITY.md 절차)로 먼저 알립니다.

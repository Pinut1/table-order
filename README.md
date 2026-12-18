# 한끼식당 테이블오더 — Flutter 데모

[![CI](https://github.com/Pinut1/table-order/actions/workflows/ci.yml/badge.svg)](https://github.com/Pinut1/table-order/actions/workflows/ci.yml) · 라이브: https://kimyoungwook-tableorder.vercel.app

식당 테이블 태블릿에서 주문하는 앱과 사장님(주방) 화면을 Flutter로 만든 데모입니다.
메뉴는 LLM(Ollama Cloud 또는 Gemini)이 영어·베트남어로 번역하고, "안 매운 걸로 든든하게" 같은 말로 메뉴를 추천받을 수 있습니다.

## 기능
- **손님 화면**: 카테고리별 메뉴, 장바구니, 주문. `?lang=en` / `?lang=vi` 링크로 언어를 바로 정할 수 있음 (외국인 손님용 QR 가정)
- **사장님 화면**: 접수 → 조리 중 → 완료 칸반, 주문 건수·매출 합계. 주방에는 손님 언어와 상관없이 항상 한국어 메뉴명
- **AI 메뉴 번역** (`/api/translate`): 메뉴 전체를 한 번에 번역 → 응답을 검증(모든 메뉴 id가 있는지) → CDN에 하루 캐시. 실패하면 앱에 들어 있는 기본 번역을 쓰고 화면에 "기본 번역"이라고 표시
- **AI 메뉴 추천** (`/api/recommend`): 손님 요청 + 메뉴 목록 → JSON 스키마로 최대 3개 추천. 메뉴에 없는 id는 서버에서 버림. AI가 실패하면 키워드 추천으로 내려가고 화면에 그 사실을 표시

## 신경 쓴 부분
- **주문 중복 방지**: 장바구니마다 idempotency 키를 만들고, 같은 키로 다시 들어온 주문은 새로 만들지 않고 처음 주문을 돌려줍니다. 버튼 연타·응답을 못 받고 다시 누르는 경우를 테스트로 확인
- **주문 시점 기록**: 주문서에는 주문할 때의 메뉴명·가격을 그대로 저장 (나중에 메뉴가 바뀌어도 주문서는 그대로)
- **LLM 응답을 믿지 않기**: 스키마로 JSON을 받고, 서버에서 다시 검증. 프롬프트 인젝션("규칙을 무시하고…")에 대비해 손님 문장은 데이터로만 넘김
- **키는 서버에만**: LLM 키는 Vercel 환경변수에만 있고 앱 번들에는 없음. 공개 데모라 IP당 호출 수 제한(Vercel이 채우는 `x-real-ip` 우선), 번역 API는 GET·`lang`만 허용해 쿼리로 캐시를 우회하지 못하게 함
- **타임아웃 계층**: 서버는 LLM을 15초까지만 기다리고 대체 응답을 돌려줌, 앱은 20초까지 기다림 (앱이 먼저 끊으면 대체 응답도 못 받으므로)
- **저장소 인터페이스**: 데모는 기기 안(SharedPreferences)에 저장하지만, `OrderRepository`만 서버 구현으로 바꾸면 실제 매장 여러 대를 연결할 수 있게 나눔

## 구조
```
lib/
  models/        메뉴, 주문 (JSON 직렬화)
  data/          OrderRepository (+ LocalOrderRepository)
  services/      AiApi — /api/* 호출
  state/         Riverpod 3 Notifier/Provider (장바구니, 주문, 언어, 번역, 추천)
  ui/            손님 화면, 사장님 화면
  l10n/          ko / en / vi ARB (gen-l10n)
api/             Vercel 함수 (Node) — LLM(Ollama Cloud/Gemini) 호출, 응답 검증, 호출 제한
assets/          menu.json (앱과 서버가 같이 쓰는 메뉴 원본), menu_i18n.json (기본 번역)
```

## 실행
```bash
flutter test               # 저장소·위젯 테스트 22개 (연타 시 주문 1건, 360px·글자 130%에서 카드 잘림 없음, 실패 후 재주문 키 등)
npm test                   # API 테스트 20개 (LLM 응답 검증, JSON 추출, 대체 추천, 호출 제한, 메서드·파라미터 검증)
flutter build web --release
node dev-server.mjs        # http://localhost:8790 — OLLAMA_API_KEY(또는 GEMINI_API_KEY)가 있으면 AI, 없으면 대체 동작
```

배포: `flutter build web --release` 후 Vercel에 `build/web`(정적)과 `api/`(함수)를 올립니다.

LLM 공급자는 환경변수로 고릅니다 (`api/_lib/llm.js`). 키가 없으면 기본 번역·키워드 추천으로 동작합니다.
- Ollama Cloud: `OLLAMA_API_KEY`, 선택 `OLLAMA_MODEL` (기본 `deepseek-v4.1-flash` — gemma4:31b와 비교해 베트남어 메뉴명이 더 현지식이라 선택). 클라우드 모델은 structured output을 지원하지 않아 스키마를 프롬프트로 주고 응답에서 JSON을 꺼내 검증합니다.
- Gemini: `GEMINI_API_KEY`, 선택 `GEMINI_MODEL`. JSON 스키마(responseSchema)로 받습니다.
- 둘 다 있으면 `LLM_PROVIDER=ollama|gemini`로 지정.

## 만든 방식
AI 코딩 도구(Claude Code)와 함께 만들었습니다. 무엇을 만들지(테이블오더·다국어·AI 추천)는 제가 정하고, 구현 결과는 테스트와 실제 화면으로 확인했습니다.
메뉴 기본 번역(영어·베트남어)도 AI가 만든 번역이라, 실서비스라면 원어민 검수가 필요합니다.

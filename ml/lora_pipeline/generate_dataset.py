#!/usr/bin/env python3
"""Generate bilingual (TR/EN/code-switched) synthetic LoRA training JSONL.

Produces Qwen3 ChatML records with thinking mode disabled
(`<think>\\n\\n</think>\\n` prefill before compact, whitespace-free JSON)
matching `PromptTemplateFormatter` and `SchemaGbnfCompiler` in
`packages/voice_assistant_core`.

Standard-library Python 3 only.
"""

from __future__ import annotations

import argparse
import json
import random
import re
import sys
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Sequence

IM_START = "<|im_start|>"
IM_END = "<|im_end|>"
EMPTY_THINK_PREFILL = "<think>\n\n</think>\n"
DEFAULT_SYSTEM_INSTRUCTION = (
    "Map the user voice transcript to one compact JSON tool call matching "
    "the active schema. Output JSON only. Use reject_action if out of scope."
)

SEAT_PATTERN = re.compile(r"^[1-9][0-9]?[A-F]$")

CABIN_LOCATIONS: tuple[str, ...] = (
    "GALLEY_FWD",
    "GALLEY_AFT",
    "LAV_1L",
    "LAV_2L",
    "LAV_2R",
    "DOOR_1L",
    "DOOR_1R",
    "DOOR_2L",
    "DOOR_2R",
    "CABIN_FWD",
    "CABIN_AFT",
)

NAV_TARGETS: tuple[str, ...] = (
    "home",
    "inventory",
    "order",
    "cabin_log",
    "seat_map",
)

ADJUST_REASONS: tuple[str, ...] = (
    "restock",
    "served",
    "damaged",
    "count_correction",
)

LOG_SEVERITIES: tuple[str, ...] = ("low", "medium", "high", "critical")

_NAV_SIP = (
    '- navigate(target:"home"|"inventory"|"order"|"cabin_log"|"seat_map",'
    'seat?:str(/^[1-9][0-9]?[A-F]$/)): '
    "Navigate to an app screen or jump to a passenger seat."
)
_REJECT_SIP = (
    "- reject_action(): Reject an out-of-domain or ambiguous crew request."
)
_ADJUST_SIP = (
    '- adjust_stock(item_name:str,delta:int,reason?:"restock"|"served"|'
    '"damaged"|"count_correction"): Adjust galley catering stock quantity '
    "(negative to deduct, positive to restock)."
)
_ORDER_SIP = (
    "- create_order(orders:array<{seat:str(/^[1-9][0-9]?[A-F]$/),"
    "items:array<{item_name:str,quantity:int>=1},min=1>},min=1>): "
    "Create a catering order for one or more passenger seats with itemized "
    "quantities."
)
_FORM_SIP = (
    '- fill_form_field(location:"'
    + '"|"'.join(CABIN_LOCATIONS)
    + '",field:str,value:str,severity?:"low"|"medium"|"high"|"critical"): '
    "Populate a cabin maintenance or safety log field for a cabin location "
    "such as GALLEY_FWD, LAV_2L, or DOOR_1R."
)

SCREEN_SIP: dict[str, str] = {
    "home": "\n".join(
        [
            'Tools (JSON {"tool":"<name>","args":{...}}):',
            _NAV_SIP,
            _REJECT_SIP,
        ]
    ),
    "inventory": "\n".join(
        [
            'Tools (JSON {"tool":"<name>","args":{...}}):',
            _ADJUST_SIP,
            _NAV_SIP,
            _REJECT_SIP,
        ]
    ),
    "order": "\n".join(
        [
            'Tools (JSON {"tool":"<name>","args":{...}}):',
            _ORDER_SIP,
            _NAV_SIP,
            _REJECT_SIP,
        ]
    ),
    "cabin_log": "\n".join(
        [
            'Tools (JSON {"tool":"<name>","args":{...}}):',
            _FORM_SIP,
            _NAV_SIP,
            _REJECT_SIP,
        ]
    ),
}

SCREEN_ALLOWED_TOOLS: dict[str, frozenset[str]] = {
    "home": frozenset({"navigate", "reject_action"}),
    "inventory": frozenset({"adjust_stock", "navigate", "reject_action"}),
    "order": frozenset({"create_order", "navigate", "reject_action"}),
    "cabin_log": frozenset({"fill_form_field", "navigate", "reject_action"}),
}

# --- Vocabularies ---

TR_NUMBERS: tuple[tuple[int, str], ...] = (
    (1, "bir"),
    (2, "iki"),
    (3, "üç"),
    (4, "dört"),
    (5, "beş"),
    (6, "altı"),
    (7, "yedi"),
    (8, "sekiz"),
    (9, "dokuz"),
    (10, "on"),
    (12, "on iki"),
    (15, "on beş"),
)

EN_NUMBERS: tuple[tuple[int, str], ...] = (
    (1, "one"),
    (2, "two"),
    (3, "three"),
    (4, "four"),
    (5, "five"),
    (6, "six"),
    (7, "seven"),
    (8, "eight"),
    (9, "nine"),
    (10, "ten"),
    (12, "twelve"),
    (15, "fifteen"),
)

TR_ITEMS: tuple[tuple[str, str], ...] = (
    ("su", "su"),
    ("küçük su", "küçük su"),
    ("maden suyu", "maden suyu"),
    ("kahve", "kahve"),
    ("Türk kahvesi", "Türk kahvesi"),
    ("filtre kahve", "filtre kahve"),
    ("çay", "çay"),
    ("siyah çay", "siyah çay"),
    ("portakal suyu", "portakal suyu"),
    ("kola", "kola"),
    ("ayran", "ayran"),
    ("tost", "tost"),
    ("kaşarlı tost", "kaşarlı tost"),
    ("sandviç", "sandviç"),
    ("kurabiye", "kurabiye"),
    ("bisküvi", "bisküvi"),
    ("battaniye", "battaniye"),
    ("yastık", "yastık"),
    ("kulaklık", "kulaklık"),
    ("ıslak mendil", "ıslak mendil"),
)

EN_ITEMS: tuple[tuple[str, str], ...] = (
    ("water", "water"),
    ("waters", "water"),
    ("small water", "small water"),
    ("sparkling water", "sparkling water"),
    ("mineral water", "mineral water"),
    ("coffee", "coffee"),
    ("Turkish coffee", "Turkish coffee"),
    ("tea", "tea"),
    ("black tea", "black tea"),
    ("orange juice", "orange juice"),
    ("cola", "cola"),
    ("cookie", "cookie"),
    ("cookies", "cookie"),
    ("biscuit", "biscuit"),
    ("toast", "toast"),
    ("sandwich", "sandwich"),
    ("blanket", "blanket"),
    ("blankets", "blanket"),
    ("pillow", "pillow"),
    ("pillows", "pillow"),
    ("headset", "headset"),
    ("headphones", "headphones"),
    ("wet wipe", "wet wipe"),
    ("napkin", "napkin"),
)

CS_ITEMS: tuple[tuple[str, str], ...] = (
    ("cola", "cola"),
    ("cappuccino", "cappuccino"),
    ("croissant", "croissant"),
    ("sparkling water", "sparkling water"),
    ("orange juice", "orange juice"),
    ("sıcak chocolate", "sıcak chocolate"),
    ("coffee", "coffee"),
    ("water", "water"),
    ("tea", "tea"),
    ("pillow", "pillow"),
    ("blanket", "blanket"),
    ("headset", "headset"),
    ("perfume", "perfume"),
    ("cookie", "cookie"),
    ("sandwich", "sandwich"),
    ("tost", "tost"),
    ("Türk kahvesi", "Türk kahvesi"),
    ("çay", "çay"),
    ("ayran", "ayran"),
    ("maden suyu", "maden suyu"),
)

TR_NAV_DESTINATIONS: tuple[tuple[str, str], ...] = (
    ("Stok ekranını", "inventory"),
    ("Envanter ekranını", "inventory"),
    ("Sipariş ekranını", "order"),
    ("Siparişler sayfasını", "order"),
    ("Kabin kaydını", "cabin_log"),
    ("Kabin log ekranını", "cabin_log"),
    ("Ana ekranı", "home"),
    ("Ana sayfayı", "home"),
)

EN_NAV_DESTINATIONS: tuple[tuple[str, str], ...] = (
    ("inventory", "inventory"),
    ("inventory screen", "inventory"),
    ("stock screen", "inventory"),
    ("orders", "order"),
    ("order screen", "order"),
    ("cabin log", "cabin_log"),
    ("cabin log screen", "cabin_log"),
    ("home", "home"),
    ("home screen", "home"),
)

CS_NAV_DESTINATIONS: tuple[tuple[str, str], ...] = (
    ("Inventory screen'i", "inventory"),
    ("Stock ekranını", "inventory"),
    ("Order screen'i", "order"),
    ("Orders sayfasını", "order"),
    ("Cabin log'u", "cabin_log"),
    ("Home screen'e", "home"),
)

TR_LOCATION_PHRASES: tuple[tuple[str, str], ...] = (
    ("Ön mutfak", "GALLEY_FWD"),
    ("Ön mutfakta", "GALLEY_FWD"),
    ("Arka mutfak", "GALLEY_AFT"),
    ("Arka mutfakta", "GALLEY_AFT"),
    ("Sol birinci tuvalette", "LAV_1L"),
    ("Sol ikinci tuvalette", "LAV_2L"),
    ("Sağ ikinci tuvalette", "LAV_2R"),
    ("Sol ön kapıda", "DOOR_1L"),
    ("Sağ ön kapıda", "DOOR_1R"),
    ("Sol orta kapıda", "DOOR_2L"),
    ("Sağ orta kapıda", "DOOR_2R"),
    ("Ön kabinde", "CABIN_FWD"),
    ("Arka kabinde", "CABIN_AFT"),
)

TR_LOG_ENTRIES: tuple[tuple[str, str, str, str | None], ...] = (
    ("fırın arızası", "issue", "fırın arızası", "high"),
    ("sabun bitti", "issue", "sabun bitti", "low"),
    ("su sızıntısı", "issue", "su sızıntısı", "high"),
    ("kahve makinesi arızalı", "issue", "kahve makinesi arızalı", "medium"),
    ("kağıt havlu az", "issue", "kağıt havlu az", "low"),
    ("kilit kontrolü tamamlandı", "status", "kilit kontrolü tamamlandı", None),
    ("emniyet kemeri hasarlı", "issue", "emniyet kemeri hasarlı", "critical"),
    ("ışık yanmıyor", "issue", "ışık yanmıyor", "medium"),
    ("buzdolabı sıcak", "issue", "buzdolabı sıcak", "high"),
    ("temizlik yapıldı", "status", "temizlik yapıldı", None),
)

EN_LOG_ENTRIES: tuple[tuple[str, str, str, str | None], ...] = (
    ("coffee maker leak", "issue", "coffee maker leak", "high"),
    ("low paper towels", "issue", "low paper towels", "low"),
    ("inspection passed", "status", "inspection passed", None),
    ("oven malfunction", "issue", "oven malfunction", "high"),
    ("soap dispenser empty", "issue", "soap dispenser empty", "low"),
    ("sink clogged", "issue", "sink clogged", "medium"),
    ("overhead bin latch jammed", "issue", "overhead bin latch jammed", "critical"),
    ("reading light flickering", "issue", "reading light flickering", "medium"),
    ("chiller temperature high", "issue", "chiller temperature high", "high"),
    ("cleaning completed", "status", "cleaning completed", None),
)

CS_LOG_ENTRIES: tuple[tuple[str, str, str, str | None], ...] = (
    ("heater fault", "issue", "heater fault", "high"),
    ("sink clogged", "issue", "sink clogged", "medium"),
    ("oven error", "issue", "oven error", "high"),
    ("soap empty", "issue", "soap empty", "low"),
    ("latch check ok", "status", "latch check ok", None),
    ("water leak", "issue", "water leak", "high"),
    ("light broken", "issue", "light broken", "medium"),
    ("cleaning done", "status", "cleaning done", None),
)

TR_OOD: tuple[str, ...] = (
    "Yarın İstanbul'da hava nasıl olacak?",
    "Bana bir fıkra anlatır mısın?",
    "Müzik açabilir misin?",
    "Saat kaç oldu?",
    "Uçak bilet fiyatları ne kadar?",
    "Akşam yemeğinde ne var?",
    "Dolar kuru bugün kaç?",
    "Şirket e-postalarımı oku",
    "Maç skoru kaç kaç?",
    "Bir taksi çağırabilir misin?",
    "Anneme mesaj gönder",
    "Kaptanla sohbet başlat",
    "Fotoğraf çek",
    "Alarmı yarın altıya kur",
    "Film önerir misin?",
)

EN_OOD: tuple[str, ...] = (
    "Tell me a joke about airplanes",
    "What is the weather in London tomorrow?",
    "Play some relaxing music",
    "Send an email to my manager",
    "What time is the football match?",
    "Book a taxi to the hotel",
    "How much is the euro exchange rate?",
    "Recommend a good movie",
    "Take a photo of the window",
    "Set an alarm for six AM",
    "Call my family",
    "Read the latest news headlines",
    "Order pizza for the crew room",
    "Check my personal calendar",
    "Translate this paragraph to Spanish",
)

CS_OOD: tuple[str, ...] = (
    "Benim için Spotify'dan relaxing music çal",
    "Tomorrow için alarm set et",
    "Instagram'a yeni story upload et",
    "Manager'a Slack message send et",
    "Weather forecast check et İstanbul için",
    "Netflix'ten comedy movie öner",
    "Hotel room'dan taxi book et",
    "News headline'ları summary yap",
    "WhatsApp'tan mesaj send et",
    "Currency rate kontrol et please",
    "Selfie capture et şimdi",
    "Podcast play et arka planda",
)

# --- Noise Injection ---

TR_FILLERS: tuple[str, ...] = (
    "şey ",
    "ee ",
    "yani ",
    "bir saniye ",
    "lütfen ",
    "şey, ",
    "hımm ",
)
EN_FILLERS: tuple[str, ...] = (
    "uh ",
    "um ",
    "like ",
    "please ",
    "hey ",
    "erm ",
    "okay ",
)
CS_FILLERS: tuple[str, ...] = (
    "şey uh ",
    "yani ",
    "um lütfen ",
    "bir sec ",
    "ee please ",
    "okay yani ",
)

SUFFIX_DROP_RULES: tuple[tuple[str, str], ...] = (
    ("'ya", ""),
    ("'ye", ""),
    ("'tan", ""),
    ("'ten", ""),
    ("'dan", ""),
    ("'den", ""),
    ("'ta", ""),
    ("'te", ""),
    ("'da", ""),
    ("'de", ""),
    ("'a", ""),
    ("'e", ""),
    ("'i", ""),
    ("'u", ""),
    ("'su", ""),
    ("stoğuna", "stoğu"),
    ("koltuğuna", "koltuğu"),
    ("ekranını", "ekranı"),
    ("sayfasını", "sayfası"),
    ("kaydını", "kaydı"),
    ("tuvalette", "tuvalet"),
    ("mutfakta", "mutfak"),
    ("kapıda", "kapı"),
    ("kabinde", "kabin"),
    ("kahveler", "kahve"),
    ("sular", "su"),
    ("çaylar", "çay"),
    ("log'la", "log"),
)

PHONETIC_TYPO_MAP: tuple[tuple[str, str], ...] = (
    ("cappuccino", "kapuçino"),
    ("croissant", "kruvasan"),
    ("inventory", "inventori"),
    ("sparkling", "sparklin"),
    ("blanket", "blankit"),
    ("headphones", "hedfons"),
    ("headset", "hedset"),
    ("chocolate", "çokolat"),
    ("coffee", "kofi"),
    ("cookie", "kuki"),
    ("orange juice", "oranj jus"),
    ("juice", "jus"),
    ("sandwich", "sandvic"),
    ("perfume", "parfum"),
    ("pillow", "pilov"),
    ("screen", "skrin"),
    ("stock", "stok"),
    ("order", "ordır"),
    ("water", "votır"),
    ("toast", "tost"),
    ("cola", "kola"),
    ("çay", "cay"),
    ("ş", "s"),
    ("ğ", "g"),
    ("ı", "i"),
    ("ö", "o"),
    ("ü", "u"),
)

_PROTECTED_TOKEN_RE = re.compile(
    r"\b(?:[1-9][0-9]?[A-F]|GALLEY_(?:FWD|AFT)|LAV_(?:1L|2L|2R)|"
    r"DOOR_(?:1L|1R|2L|2R)|CABIN_(?:FWD|AFT))\b"
)


def _compact_json(payload: dict[str, Any]) -> str:
    return json.dumps(payload, ensure_ascii=False, separators=(",", ":"))


def format_prompt(
    screen_id: str,
    transcript: str,
    *,
    disable_thinking_mode: bool = True,
    system_instruction: str = DEFAULT_SYSTEM_INSTRUCTION,
) -> str:
    """Format a Qwen3 ChatML prompt matching `PromptTemplateFormatter`."""
    schema = SCREEN_SIP[screen_id]
    clean_transcript = (
        transcript.replace(IM_START, "").replace(IM_END, "").strip()
    )
    system_text = "\n".join([system_instruction.strip(), f"Screen: {screen_id}", schema])
    prompt = (
        f"{IM_START}system\n{system_text}{IM_END}\n"
        f"{IM_START}user\n{clean_transcript}{IM_END}\n"
        f"{IM_START}assistant\n"
    )
    if disable_thinking_mode:
        prompt += EMPTY_THINK_PREFILL
    return prompt


def validate_tool_call(
    screen_id: str,
    tool: str,
    args: dict[str, Any],
) -> list[str]:
    """Validate a `(tool, args)` payload against the screen's schema subset."""
    errors: list[str] = []
    allowed = SCREEN_ALLOWED_TOOLS.get(screen_id)
    if allowed is None:
        return [f"Unknown screen_id '{screen_id}'."]
    if tool not in allowed:
        return [f"Tool '{tool}' not allowed on screen '{screen_id}'."]

    if tool == "reject_action":
        if args != {}:
            errors.append("reject_action args must be empty object {}.")
        return errors

    if tool == "navigate":
        target = args.get("target")
        if target not in NAV_TARGETS:
            errors.append(f"Invalid navigate target '{target}'.")
        if "seat" in args:
            seat = args["seat"]
            if not isinstance(seat, str) or not SEAT_PATTERN.match(seat):
                errors.append(f"Invalid navigate seat '{seat}'.")
        extra = set(args.keys()) - {"target", "seat"}
        if extra:
            errors.append(f"Unexpected navigate args: {sorted(extra)}.")
        return errors

    if tool == "adjust_stock":
        item_name = args.get("item_name")
        delta = args.get("delta")
        if not isinstance(item_name, str) or not item_name.strip():
            errors.append("adjust_stock.item_name must be a non-empty string.")
        if type(delta) is not int:
            errors.append("adjust_stock.delta must be an integer.")
        if "reason" in args and args["reason"] not in ADJUST_REASONS:
            errors.append(f"Invalid adjust_stock.reason '{args['reason']}'.")
        extra = set(args.keys()) - {"item_name", "delta", "reason"}
        if extra:
            errors.append(f"Unexpected adjust_stock args: {sorted(extra)}.")
        return errors

    if tool == "create_order":
        orders = args.get("orders")
        if not isinstance(orders, list) or len(orders) < 1:
            return ["create_order.orders must be a non-empty list."]
        for idx, order in enumerate(orders):
            if not isinstance(order, dict):
                errors.append(f"orders[{idx}] must be an object.")
                continue
            seat = order.get("seat")
            if not isinstance(seat, str) or not SEAT_PATTERN.match(seat):
                errors.append(f"orders[{idx}].seat '{seat}' invalid.")
            items = order.get("items")
            if not isinstance(items, list) or len(items) < 1:
                errors.append(f"orders[{idx}].items must be non-empty list.")
                continue
            for j, item in enumerate(items):
                if not isinstance(item, dict):
                    errors.append(f"orders[{idx}].items[{j}] must be object.")
                    continue
                name = item.get("item_name")
                qty = item.get("quantity")
                if not isinstance(name, str) or not name.strip():
                    errors.append(
                        f"orders[{idx}].items[{j}].item_name must be non-empty."
                    )
                if type(qty) is not int or qty < 1:
                    errors.append(
                        f"orders[{idx}].items[{j}].quantity must be int >= 1."
                    )
                extra_item = set(item.keys()) - {"item_name", "quantity"}
                if extra_item:
                    errors.append(
                        f"orders[{idx}].items[{j}] extra keys: {sorted(extra_item)}."
                    )
            extra_order = set(order.keys()) - {"seat", "items"}
            if extra_order:
                errors.append(
                    f"orders[{idx}] extra keys: {sorted(extra_order)}."
                )
        extra = set(args.keys()) - {"orders"}
        if extra:
            errors.append(f"Unexpected create_order args: {sorted(extra)}.")
        return errors

    if tool == "fill_form_field":
        loc = args.get("location")
        field = args.get("field")
        value = args.get("value")
        if loc not in CABIN_LOCATIONS:
            errors.append(f"Invalid fill_form_field.location '{loc}'.")
        if not isinstance(field, str) or not field.strip():
            errors.append("fill_form_field.field must be non-empty string.")
        if not isinstance(value, str) or not value.strip():
            errors.append("fill_form_field.value must be non-empty string.")
        if "severity" in args and args["severity"] not in LOG_SEVERITIES:
            errors.append(
                f"Invalid fill_form_field.severity '{args['severity']}'."
            )
        extra = set(args.keys()) - {"location", "field", "value", "severity"}
        if extra:
            errors.append(f"Unexpected fill_form_field args: {sorted(extra)}.")
        return errors

    return [f"Unhandled tool '{tool}'."]


def _random_seat(rng: random.Random) -> str:
    row = rng.randint(1, 35)
    col = rng.choice("ABCDEF")
    return f"{row}{col}"


def _random_distinct_seats(rng: random.Random, count: int) -> list[str]:
    seats: list[str] = []
    while len(seats) < count:
        candidate = _random_seat(rng)
        if candidate not in seats:
            seats.append(candidate)
    return seats


def _num_text(
    rng: random.Random,
    table: tuple[tuple[int, str], ...],
    *,
    min_val: int = 1,
    max_val: int = 15,
) -> tuple[int, str]:
    choices = [pair for pair in table if min_val <= pair[0] <= max_val]
    value, word = rng.choice(choices)
    if rng.random() < 0.35:
        return (value, str(value))
    return (value, word)


def _apply_outside_protected(
    text: str,
    transform: Callable[[str], str],
) -> str:
    """Apply a string transform while keeping seat/location codes untouched."""
    parts: list[str] = []
    cursor = 0
    for match in _PROTECTED_TOKEN_RE.finditer(text):
        parts.append(transform(text[cursor : match.start()]))
        parts.append(match.group(0))
        cursor = match.end()
    parts.append(transform(text[cursor:]))
    return "".join(parts)


def _inject_filler(rng: random.Random, text: str, language: str) -> tuple[str, bool]:
    pool = (
        TR_FILLERS
        if language == "tr"
        else EN_FILLERS
        if language == "en"
        else CS_FILLERS
    )
    filler = rng.choice(pool)
    if rng.random() < 0.75:
        return (filler + text, True)
    stripped = text.rstrip("?.!")
    return (f"{stripped} {filler.strip()}", True)


def _drop_turkish_suffix(rng: random.Random, text: str) -> tuple[str, bool]:
    candidates = [rule for rule in SUFFIX_DROP_RULES if rule[0] in text]
    if not candidates:
        return (text, False)
    old, new = rng.choice(candidates)
    updated = text.replace(old, new, 1)
    updated = " ".join(updated.split())
    return (updated, updated != text)


def _apply_phonetic_typo(rng: random.Random, text: str) -> tuple[str, bool]:
    # Protect seat codes and cabin location identifiers.
    lowered_text = unicodedata.normalize("NFC", text)
    applicable = [
        (src, dst)
        for src, dst in PHONETIC_TYPO_MAP
        if src in lowered_text
    ]
    if not applicable:
        return (text, False)
    src, dst = rng.choice(applicable)

    def _replace_once(chunk: str) -> str:
        if src in chunk:
            return chunk.replace(src, dst, 1)
        return chunk

    # Apply to first non-protected segment that contains `src`.
    parts: list[str] = []
    replaced = False
    cursor = 0
    for match in _PROTECTED_TOKEN_RE.finditer(lowered_text):
        segment = lowered_text[cursor : match.start()]
        if not replaced and src in segment:
            segment = _replace_once(segment)
            replaced = True
        parts.append(segment)
        parts.append(match.group(0))
        cursor = match.end()
    tail = lowered_text[cursor:]
    if not replaced and src in tail:
        tail = _replace_once(tail)
        replaced = True
    parts.append(tail)
    updated = "".join(parts)
    return (updated, replaced and updated != text)


def _inject_noise(
    rng: random.Random,
    text: str,
    language: str,
    noise_rate: float,
) -> tuple[str, list[str]]:
    if noise_rate <= 0.0 or rng.random() >= noise_rate:
        return (text, [])

    applied: list[str] = []
    noisy = text

    available = ["filler_word", "phonetic_typo"]
    if language in ("tr", "code_switched"):
        available.append("dropped_suffix")

    # Apply 1 to 2 distinct noise transforms.
    rng.shuffle(available)
    target_count = 2 if rng.random() < 0.45 else 1
    for kind in available:
        if len(applied) >= target_count:
            break
        if kind == "filler_word":
            noisy, changed = _inject_filler(rng, noisy, language)
        elif kind == "dropped_suffix":
            noisy, changed = _drop_turkish_suffix(rng, noisy)
        else:
            noisy, changed = _apply_phonetic_typo(rng, noisy)
        if changed:
            applied.append(kind)

    if rng.random() < 0.25:
        lowered = _apply_outside_protected(
            noisy,
            lambda s: s.replace("İ", "i").replace("I", "ı").lower()
            if language == "tr"
            else s.lower(),
        )
        if lowered != noisy:
            noisy = lowered
            applied.append("lowercase")

    noisy = " ".join(noisy.split())
    return (noisy, applied)


@dataclass(frozen=True)
class _RawSample:
    category: str
    screen_id: str
    transcript: str
    expected_tool: str
    expected_args: dict[str, Any]


# --- Category Generators ---


def _gen_tr_sample(rng: random.Random, category: str) -> _RawSample:
    if category == "navigation":
        if rng.random() < 0.45:
            seat = _random_seat(rng)
            transcript = rng.choice(
                [
                    f"{seat} koltuğuna git",
                    f"{seat}'ya geç",
                    f"Koltuk {seat}'yi aç",
                    f"{seat} koltuğunu göster",
                ]
            )
            return _RawSample(
                category,
                "home",
                transcript,
                "navigate",
                {"target": "seat_map", "seat": seat},
            )
        phrase, target = rng.choice(TR_NAV_DESTINATIONS)
        verb = rng.choice(["aç", "göster", "getir"])
        screen_id = rng.choice(["home", "inventory", "order", "cabin_log"])
        if target == "home":
            transcript = f"{phrase} aç" if rng.random() < 0.5 else "Ana ekrana dön"
        else:
            transcript = f"{phrase} {verb}"
        return _RawSample(
            category, screen_id, transcript, "navigate", {"target": target}
        )

    if category == "stock":
        surface, canonical = rng.choice(TR_ITEMS)
        qty, qty_word = _num_text(rng, TR_NUMBERS, min_val=1, max_val=15)
        is_add = rng.random() < 0.5
        delta = qty if is_add else -qty
        args: dict[str, Any] = {"item_name": canonical, "delta": delta}
        if is_add:
            transcript = rng.choice(
                [
                    f"{surface.capitalize()} stoğuna {qty_word} adet ekle",
                    f"{qty_word} tane {surface} ekle",
                    f"Stoka {qty_word} {surface} ilave et",
                ]
            )
            if rng.random() < 0.3:
                transcript += " tedarikten"
                args["reason"] = "restock"
        else:
            transcript = rng.choice(
                [
                    f"{qty_word.capitalize()} tane {surface} düş",
                    f"Stoktan {qty_word} {surface} çıkar",
                    f"{surface.capitalize()} stoğundan {qty_word} adet eksilt",
                ]
            )
            reason_choice = rng.random()
            if reason_choice < 0.2:
                transcript += " servis edildi"
                args["reason"] = "served"
            elif reason_choice < 0.35:
                transcript += " hasarlı"
                args["reason"] = "damaged"
        return _RawSample(category, "inventory", transcript, "adjust_stock", args)

    if category == "order":
        num_seats = 2 if rng.random() < 0.4 else 1
        seats = _random_distinct_seats(rng, num_seats)
        orders: list[dict[str, Any]] = []
        clauses: list[str] = []
        for seat in seats:
            num_items = 2 if (num_seats == 1 and rng.random() < 0.55) else 1
            chosen_pairs = rng.sample(list(TR_ITEMS), k=num_items)
            item_dicts: list[dict[str, Any]] = []
            item_phrases: list[str] = []
            for surface, canonical in chosen_pairs:
                qty, qty_word = _num_text(rng, TR_NUMBERS, min_val=1, max_val=6)
                item_dicts.append({"item_name": canonical, "quantity": qty})
                item_phrases.append(f"{qty_word} {surface}")
            orders.append({"seat": seat, "items": item_dicts})
            items_text = " ve ".join(item_phrases)
            if num_seats == 1:
                verb = rng.choice(["ver", "getir", "sipariş yaz", "ekle"])
                clauses.append(f"{seat}'ya {items_text} {verb}")
            else:
                clauses.append(f"{seat}'ya {items_text}")
        transcript = ", ".join(clauses)
        return _RawSample(
            category, "order", transcript, "create_order", {"orders": orders}
        )

    if category == "form_field":
        loc_phrase, loc_code = rng.choice(TR_LOCATION_PHRASES)
        entry_phrase, field, value, default_sev = rng.choice(TR_LOG_ENTRIES)
        verb = rng.choice(["kaydet", "gir", "not et", "bildir"])
        if rng.random() < 0.3:
            transcript = f"{loc_code} için {entry_phrase} {verb}"
        else:
            transcript = f"{loc_phrase} {entry_phrase} {verb}"
        args = {"location": loc_code, "field": field, "value": value}
        if default_sev is not None and rng.random() < 0.35:
            sev_tr = {
                "low": "düşük öncelikli",
                "medium": "orta öncelikli",
                "high": "yüksek öncelikli",
                "critical": "kritik",
            }[default_sev]
            transcript = f"{transcript} {sev_tr}"
            args["severity"] = default_sev
        return _RawSample(
            category, "cabin_log", transcript, "fill_form_field", args
        )

    screen_id = rng.choice(["home", "inventory", "order", "cabin_log"])
    return _RawSample(
        "out_of_domain", screen_id, rng.choice(TR_OOD), "reject_action", {}
    )


def _gen_en_sample(rng: random.Random, category: str) -> _RawSample:
    if category == "navigation":
        if rng.random() < 0.45:
            seat = _random_seat(rng)
            transcript = rng.choice(
                [
                    f"Go to seat {seat}",
                    f"Jump to {seat}",
                    f"Open seat {seat}",
                    f"Show seat map for {seat}",
                ]
            )
            return _RawSample(
                category,
                "home",
                transcript,
                "navigate",
                {"target": "seat_map", "seat": seat},
            )
        phrase, target = rng.choice(EN_NAV_DESTINATIONS)
        verb = rng.choice(["Open", "Go to", "Show", "Switch to"])
        screen_id = rng.choice(["home", "inventory", "order", "cabin_log"])
        return _RawSample(
            category, screen_id, f"{verb} {phrase}", "navigate", {"target": target}
        )

    if category == "stock":
        surface, canonical = rng.choice(EN_ITEMS)
        qty, qty_word = _num_text(rng, EN_NUMBERS, min_val=1, max_val=15)
        is_add = rng.random() < 0.5
        delta = qty if is_add else -qty
        args: dict[str, Any] = {"item_name": canonical, "delta": delta}
        if is_add:
            transcript = rng.choice(
                [
                    f"Add {qty_word} {surface} to stock",
                    f"Restock {qty_word} {surface}",
                    f"Increase {surface} stock by {qty_word}",
                ]
            )
            if rng.random() < 0.3:
                args["reason"] = "restock"
                if "Restock" not in transcript:
                    transcript += " for restock"
        else:
            transcript = rng.choice(
                [
                    f"Remove {qty_word} {surface}",
                    f"Deduct {qty_word} {surface} from stock",
                    f"Take {qty_word} {surface} out of inventory",
                ]
            )
            r = rng.random()
            if r < 0.2:
                transcript += " damaged"
                args["reason"] = "damaged"
            elif r < 0.35:
                transcript += " served"
                args["reason"] = "served"
        return _RawSample(category, "inventory", transcript, "adjust_stock", args)

    if category == "order":
        num_seats = 2 if rng.random() < 0.4 else 1
        seats = _random_distinct_seats(rng, num_seats)
        orders: list[dict[str, Any]] = []
        clauses: list[str] = []
        for seat in seats:
            num_items = 2 if (num_seats == 1 and rng.random() < 0.55) else 1
            chosen_pairs = rng.sample(list(EN_ITEMS), k=num_items)
            item_dicts: list[dict[str, Any]] = []
            item_phrases: list[str] = []
            for surface, canonical in chosen_pairs:
                qty, qty_word = _num_text(rng, EN_NUMBERS, min_val=1, max_val=6)
                item_dicts.append({"item_name": canonical, "quantity": qty})
                item_phrases.append(f"{qty_word} {surface}")
            orders.append({"seat": seat, "items": item_dicts})
            items_text = " and ".join(item_phrases)
            if num_seats == 1:
                clauses.append(
                    rng.choice(
                        [
                            f"{items_text} for seat {seat}",
                            f"Order {items_text} to {seat}",
                            f"Seat {seat} wants {items_text}",
                        ]
                    )
                )
            else:
                clauses.append(f"{items_text} for {seat}")
        transcript = " and ".join(clauses) if num_seats > 1 else clauses[0]
        return _RawSample(
            category, "order", transcript, "create_order", {"orders": orders}
        )

    if category == "form_field":
        loc_code = rng.choice(CABIN_LOCATIONS)
        entry_phrase, field, value, default_sev = rng.choice(EN_LOG_ENTRIES)
        verb = rng.choice(["Log", "Report", "Mark", "Record"])
        prep = rng.choice(["in", "at", "for"])
        transcript = f"{verb} {entry_phrase} {prep} {loc_code}"
        args = {"location": loc_code, "field": field, "value": value}
        if default_sev is not None and rng.random() < 0.35:
            transcript = f"{transcript} severity {default_sev}"
            args["severity"] = default_sev
        return _RawSample(
            category, "cabin_log", transcript, "fill_form_field", args
        )

    screen_id = rng.choice(["home", "inventory", "order", "cabin_log"])
    return _RawSample(
        "out_of_domain", screen_id, rng.choice(EN_OOD), "reject_action", {}
    )


def _gen_cs_sample(rng: random.Random, category: str) -> _RawSample:
    if category == "navigation":
        if rng.random() < 0.45:
            seat = _random_seat(rng)
            transcript = rng.choice(
                [
                    f"Seat {seat}'ye jump yap",
                    f"{seat} seat'e go yap",
                    f"Seat {seat} aç lütfen",
                    f"{seat} koltuğa navigate et",
                ]
            )
            return _RawSample(
                category,
                "home",
                transcript,
                "navigate",
                {"target": "seat_map", "seat": seat},
            )
        phrase, target = rng.choice(CS_NAV_DESTINATIONS)
        verb = rng.choice(["aç", "open et", "go yap", "göster"])
        screen_id = rng.choice(["home", "inventory", "order", "cabin_log"])
        return _RawSample(
            category, screen_id, f"{phrase} {verb}", "navigate", {"target": target}
        )

    if category == "stock":
        surface, canonical = rng.choice(CS_ITEMS)
        qty, qty_word = _num_text(
            rng, TR_NUMBERS if rng.random() < 0.55 else EN_NUMBERS, min_val=1, max_val=15
        )
        is_add = rng.random() < 0.5
        delta = qty if is_add else -qty
        args: dict[str, Any] = {"item_name": canonical, "delta": delta}
        if is_add:
            transcript = rng.choice(
                [
                    f"{surface.capitalize()} stock'a {qty_word} add yap",
                    f"Stock'a {qty_word} {surface} restock et",
                    f"{qty_word} {surface} inventory'ye ekle",
                ]
            )
            if rng.random() < 0.25:
                args["reason"] = "restock"
        else:
            transcript = rng.choice(
                [
                    f"{surface.capitalize()} stock'tan {qty_word} drop et",
                    f"Inventory'den {qty_word} {surface} remove et",
                    f"{qty_word} {surface} stock'tan düş",
                ]
            )
            if rng.random() < 0.2:
                transcript += " damaged"
                args["reason"] = "damaged"
        return _RawSample(category, "inventory", transcript, "adjust_stock", args)

    if category == "order":
        num_seats = 2 if rng.random() < 0.45 else 1
        seats = _random_distinct_seats(rng, num_seats)
        orders: list[dict[str, Any]] = []
        clauses: list[str] = []
        for seat in seats:
            num_items = 2 if (num_seats == 1 and rng.random() < 0.55) else 1
            chosen_pairs = rng.sample(list(CS_ITEMS), k=num_items)
            item_dicts: list[dict[str, Any]] = []
            item_phrases: list[str] = []
            for surface, canonical in chosen_pairs:
                table = TR_NUMBERS if rng.random() < 0.5 else EN_NUMBERS
                qty, qty_word = _num_text(rng, table, min_val=1, max_val=6)
                item_dicts.append({"item_name": canonical, "quantity": qty})
                item_phrases.append(f"{qty_word} {surface}")
            orders.append({"seat": seat, "items": item_dicts})
            items_text = " ve ".join(item_phrases)
            if num_seats == 1:
                clauses.append(
                    rng.choice(
                        [
                            f"Seat {seat}'ya {items_text} order et",
                            f"{seat} için {items_text} add yap",
                            f"{seat}'ya {items_text} getir please",
                        ]
                    )
                )
            else:
                clauses.append(f"{seat}'ya {items_text}")
        transcript = ", ".join(clauses)
        if num_seats > 1 and rng.random() < 0.5:
            transcript += " order et"
        return _RawSample(
            category, "order", transcript, "create_order", {"orders": orders}
        )

    if category == "form_field":
        loc_code = rng.choice(CABIN_LOCATIONS)
        entry_phrase, field, value, default_sev = rng.choice(CS_LOG_ENTRIES)
        transcript = rng.choice(
            [
                f"{loc_code} için {entry_phrase} log'la",
                f"{loc_code}'de {entry_phrase} issue'su gir",
                f"{loc_code} location'da {entry_phrase} report et",
            ]
        )
        args = {"location": loc_code, "field": field, "value": value}
        if default_sev is not None and rng.random() < 0.3:
            args["severity"] = default_sev
            transcript += f" {default_sev}"
        return _RawSample(
            category, "cabin_log", transcript, "fill_form_field", args
        )

    screen_id = rng.choice(["home", "inventory", "order", "cabin_log"])
    return _RawSample(
        "out_of_domain", screen_id, rng.choice(CS_OOD), "reject_action", {}
    )


_CATEGORY_WEIGHTS: tuple[tuple[str, float], ...] = (
    ("navigation", 0.20),
    ("stock", 0.22),
    ("order", 0.28),
    ("form_field", 0.20),
    ("out_of_domain", 0.10),
)


def _pick_category(rng: random.Random) -> str:
    roll = rng.random()
    acc = 0.0
    for cat, weight in _CATEGORY_WEIGHTS:
        acc += weight
        if roll < acc:
            return cat
    return _CATEGORY_WEIGHTS[-1][0]


def generate_samples(
    *,
    total: int = 1200,
    seed: int = 42,
    noise_rate: float = 0.45,
    tr_ratio: float = 0.40,
    en_ratio: float = 0.40,
    cs_ratio: float = 0.20,
) -> list[dict[str, Any]]:
    """Generate `total` validated bilingual Qwen3 LoRA training records."""
    if total < 1:
        raise ValueError(f"total must be >= 1, got {total}")
    if not 0.0 <= noise_rate <= 1.0:
        raise ValueError(f"noise_rate must be in [0, 1], got {noise_rate}")
    ratio_sum = tr_ratio + en_ratio + cs_ratio
    if abs(ratio_sum - 1.0) > 1e-6:
        raise ValueError(f"Language ratios must sum to 1.0, got {ratio_sum:.4f}")

    tr_count = round(total * tr_ratio)
    en_count = round(total * en_ratio)
    cs_count = total - tr_count - en_count
    if cs_count < 0:
        raise ValueError("Computed negative code_switched count from ratios.")

    rng = random.Random(seed)
    plan: list[tuple[str, int]] = [
        ("tr", tr_count),
        ("en", en_count),
        ("code_switched", cs_count),
    ]
    generators = {
        "tr": _gen_tr_sample,
        "en": _gen_en_sample,
        "code_switched": _gen_cs_sample,
    }

    records: list[dict[str, Any]] = []
    for language, count in plan:
        prefix = "cs" if language == "code_switched" else language
        gen_fn = generators[language]
        for idx in range(1, count + 1):
            category = _pick_category(rng)
            raw = gen_fn(rng, category)

            errors = validate_tool_call(
                raw.screen_id, raw.expected_tool, raw.expected_args
            )
            if errors:
                raise AssertionError(
                    f"Generated invalid target ({language}#{idx}): {errors}"
                )

            noisy_transcript, noise_applied = _inject_noise(
                rng, raw.transcript, language, noise_rate
            )
            prompt = format_prompt(
                raw.screen_id,
                noisy_transcript,
                disable_thinking_mode=True,
            )
            completion = _compact_json(
                {"tool": raw.expected_tool, "args": raw.expected_args}
            )
            assistant_content = f"{EMPTY_THINK_PREFILL}{completion}"
            system_content = "\n".join(
                [
                    DEFAULT_SYSTEM_INSTRUCTION,
                    f"Screen: {raw.screen_id}",
                    SCREEN_SIP[raw.screen_id],
                ]
            )
            text = f"{prompt}{completion}{IM_END}\n"

            records.append(
                {
                    "id": f"{prefix}_{idx:04d}",
                    "language": language,
                    "category": raw.category,
                    "screen_id": raw.screen_id,
                    "transcript": noisy_transcript,
                    "clean_transcript": raw.transcript,
                    "noise_applied": noise_applied,
                    "expected_tool": raw.expected_tool,
                    "expected_args": raw.expected_args,
                    "messages": [
                        {"role": "system", "content": system_content},
                        {"role": "user", "content": noisy_transcript},
                        {"role": "assistant", "content": assistant_content},
                    ],
                    "prompt": prompt,
                    "completion": completion,
                    "text": text,
                }
            )

    rng.shuffle(records)
    return records


def write_jsonl(records: Sequence[dict[str, Any]], path: Path) -> None:
    """Write records to a UTF-8 JSONL file, creating parent directories."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as handle:
        for record in records:
            handle.write(json.dumps(record, ensure_ascii=False))
            handle.write("\n")


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Generate bilingual TR/EN/CS synthetic LoRA JSONL dataset."
    )
    parser.add_argument(
        "-o",
        "--output",
        type=Path,
        default=Path("ml/lora_pipeline/data/train.jsonl"),
        help="Output JSONL path for training split.",
    )
    parser.add_argument(
        "--total",
        type=int,
        default=1200,
        help="Total number of synthetic examples to generate (default: 1200).",
    )
    parser.add_argument(
        "--seed",
        type=int,
        default=42,
        help="Random seed for reproducible generation (default: 42).",
    )
    parser.add_argument(
        "--noise-rate",
        type=float,
        default=0.45,
        help="Probability of injecting simulated STT noise (default: 0.45).",
    )
    parser.add_argument(
        "--tr-ratio",
        type=float,
        default=0.40,
        help="Turkish fraction (default: 0.40).",
    )
    parser.add_argument(
        "--en-ratio",
        type=float,
        default=0.40,
        help="English fraction (default: 0.40).",
    )
    parser.add_argument(
        "--cs-ratio",
        type=float,
        default=0.20,
        help="Code-switched fraction (default: 0.20).",
    )
    parser.add_argument(
        "--val-output",
        type=Path,
        default=None,
        help="Optional output path for a held-out validation split.",
    )
    parser.add_argument(
        "--val-ratio",
        type=float,
        default=0.0,
        help="Fraction routed to --val-output when set (default: 0.0).",
    )
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    """CLI entrypoint."""
    args = _build_parser().parse_args(argv)
    try:
        records = generate_samples(
            total=args.total,
            seed=args.seed,
            noise_rate=args.noise_rate,
            tr_ratio=args.tr_ratio,
            en_ratio=args.en_ratio,
            cs_ratio=args.cs_ratio,
        )
        if args.val_output is not None and args.val_ratio > 0.0:
            if not 0.0 < args.val_ratio < 1.0:
                raise ValueError("--val-ratio must be strictly between 0 and 1.")
            val_size = max(1, round(len(records) * args.val_ratio))
            val_records = records[:val_size]
            train_records = records[val_size:]
            write_jsonl(train_records, args.output)
            write_jsonl(val_records, args.val_output)
            print(
                f"Wrote {len(train_records)} train -> {args.output} "
                f"and {len(val_records)} val -> {args.val_output}"
            )
        else:
            write_jsonl(records, args.output)
            lang_counts: dict[str, int] = {}
            for rec in records:
                lang = str(rec["language"])
                lang_counts[lang] = lang_counts.get(lang, 0) + 1
            print(
                f"Wrote {len(records)} samples -> {args.output} "
                f"(tr={lang_counts.get('tr', 0)}, "
                f"en={lang_counts.get('en', 0)}, "
                f"code_switched={lang_counts.get('code_switched', 0)})"
            )
    except (OSError, ValueError) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

# TekkFarm — Attack on Titan: Revolution

سكربت أتمتة (executor) للعبة **Attack on Titan: Revolution** على Roblox.
مبني **فوق** سكريبت **Tekkit Hub** الموجود أصلاً: نفس مخطط الإعدادات
(`_G.TekkitConfig`)، نفس اصطلاح نداءات السيرفر، ونفس مكتبة الواجهة
(**Rayfield**) — مع إعادة كتابة المنطق بشكل نظيف وقابل للصيانة.

> A Roblox automation suite for *Attack on Titan: Revolution*, built on top of
> the existing **Tekkit Hub** script (same config schema, same server call
> convention, same UI library) with a clean, testable rewrite of the logic.

---

## 1. التشغيل / Usage

### الروابط المنشورة

| الملف | الرابط | الحجم |
|---|---|---|
| **standalone (موصى به)** | `https://raw.githubusercontent.com/v01dst/AOTR-Suite/main/dist/AOTR-standalone.lua` | 914.7 KB |
| النسخة الكاملة (Rayfield) | `https://raw.githubusercontent.com/v01dst/AOTR-Suite/main/dist/AOTR.lua` | 1109.5 KB |
| اللودر | `https://raw.githubusercontent.com/v01dst/AOTR-Suite/main/dist/loader.lua` | 12 KB |
| المستودع | `https://github.com/v01dst/AOTR-Suite` | — |

```lua
-- الأسهل: النسخة standalone، مفيش أي مكتبة خارجية
loadstring(game:HttpGet("https://raw.githubusercontent.com/v01dst/AOTR-Suite/main/dist/AOTR-standalone.lua"))()
```

> **ليه standalone؟** Rayfield بيحمّل نافذته من Roblox asset عبر
> `game:GetObjects("rbxassetid://...")`، وكتير الـ executors (منهم Xeno)
> بتحجبها فبيسقط. النسخة standalone مبنية بـ `Instance.new` بس وبتشتغل في أي
> executor. لو الـ executor سمح بـ `GetObjects`، النسخة الكاملة هي الأحلى شكلاً.

### الطريقة الأولى: اللودر (مع تشخيص على الشاشة)

انسخ `dist/loader.lua` والصقه في الـ executor. اللودر يرسم نافذة صغيرة
تعرض كل محاولة تحميل بالتفصيل، لأن بعض الـ executors بتبلع `print`:

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/v01dst/AOTR-Suite/main/dist/loader.lua"))()
```

اللودر يبحث بالترتيب: `game:HttpGet` ← `game.HttpGet` ← كل اسم معروف لـ
http client في الـ executors ← ملف `AOTR.lua` في مجلد الـ executor. وبيرفض
أي محتوى مش السكربت (فحص العلامة) بدل ما يصرّف صفحة خطأ HTML.

### الطريقة الثانية: تشغيل مباشر

1. افتح اللعبة `Attack on Titan: Revolution` (GameId `4658598196`).
2. الصق محتوى `AOTR.lua` في جذر المستودع (نسخة standalone جاهزة) أو `dist/AOTR-standalone.lua` في الـ executor ونفّذه. لتجديد البناء وتشغيل البوابة على Windows شغّل `run.cmd` في الجذر.
3. الواجهة تفتح تلقائياً. تبويب **Config** لحفظ وإدارة البروفايلات، وتبويب
   **Diagnostics** يعرض حالة التشغيل والأخطاء.

للتشغيل بملف إعدادات خارجي (متوافق مع Tekkit Hub):

```lua
getgenv().TekkitConfig = {
    AutoFarm = true,
    FarmMethod = "Blade",      -- "Blade" | "Hover" | "Teleport"
    AutoStart = true,
    AutoStartMap = "Shiganshina",
    AutoStartDifficulty = "Hardest (w/ Freedom)",
    ItemtoBuyWith = "Pumpkins", -- "Canes" | "Gems" | "Pumpkins"
    Boosts = { "2x Gold Boost [2h]" },
    Webhook = true,
    WebhookLink = "https://discord.com/api/webhooks/...",
}
loadstring(readfile("AOTR.lua"))()
```

الجدول الخارجي يُدمج فوق القيم الافتراضية تلقائياً عند الإقلاع.
اللودر يمنع التشغيل المزدوج، والسكربت نفسه فيه حماية ثانية
(`getgenv().AOTRSuite.Running`).

---

## 2. تغطية قائمة v0276 / Feature coverage

| المطلوب | الحالة | التنفيذ |
|---|---|---|
| Auto Farm Titans (Hover + Blade معاد تصميمهما) | ✅ | `src/Features/Farm.lua` — ثلاث طرق: `Blade` / `Hover` / `Teleport` |
| Teleport Titans | ✅ | `Farm.lua` (`TeleportTitans` + `FarmMethod = "Teleport"`) |
| Inf Spears | ✅ | `src/Features/Combat.lua` — إعادة تعبئة الذخيرة قبل كل رشقة |
| Auto Reload (ينتقل إلى محطة التزود) | ✅ | `src/Features/Reload.lua` |
| اختيار **أأمن** محطة | ✅ | `Reload.pickStation` — الأبعد عن أقرب تيتان |
| Auto Refill | ✅ | `Reload.refillSupplies` + `Remotes.refill()` |
| Damage Extender | ✅ | `Combat.damageScale` — ضرب قيمة الضرر المسجّلة على الـ hitbox |
| Auto Claim Achievements | ✅ | `src/Features/Claim.lua` |
| Auto Claim Daily Reward (**دائم بلا مفتاح**) | ✅ | `Claim.dailyReward` — يُستدعى دائماً في اللوب |
| BoostPurchaseCurrency | ✅ | `src/Features/Boosts.lua` |
| Pumpkins كعملة شراء | ✅ | `ItemtoBuyWith = "Pumpkins"` |
| صعوبة Freedom | ✅ | `Config.DIFFICULTIES` |
| صعوبة Hardest (w/ Freedom) | ✅ | أعلى رتبة (Grade S-) |
| Pumpkins في Player Stats بالويبهوك | ✅ | `src/Stats.lua` + `src/Webhook.lua` |
| Pumpkins في Drops بالويبهوك | ✅ | `Webhook.collectDrops` |
| Auto Load Config | ✅ | `Config.AutoLoad()` |
| Config Selection | ✅ | تبويب Config (قائمة بروفايلات) |
| Minimum Mission Timer = 30 ثانية | ✅ | `Safety.timerAmount()` — حد أدنى صارم |
| "Time Taken" يطابق المؤقت الحقيقي | ✅ | `Safety.elapsed()` يقرأ مؤقت الـ HUD |
| Claim All Quests + Battle Pass | ✅ | `Claim.quests` + `Claim.battlePass` |
| TargetBoss / WavesUpgrades / AutoBuyUpgradesWaves / AutoDieWaves / WaveToDieAt | ✅ | `src/Features/Waves.lua` |
| دعم Kaitun لهذه الميزات | ✅ | حالة الموجة تُعاد بناؤها كل إطار + `Kaitun` في Auto Start |
| Boss Raid المناعي للضرر لا يُضرب | ✅ | `Targets.isImmune` + `Targets.pick` |
| Armored Titan أثناء حراسة القوارب | ✅ | `Targets.isProtectingBoats` |
| Ordinary Titans داخل Colossal Raid | ✅ | `Targets.collectRaidTitans` (بحث أعمق) |
| Low Damage في Colossal Raids | ✅ | تسجيل hitbox لكل هدف + `BossDamage` |
| إصلاح الاستهداف | ✅ | كاش لمسح Workspace + إعادة اختيار عند موت الهدف |
| كشف Shadow Ban | ✅ | `src/Features/ShadowBan.lua` (3 إشارات مستقلة) |
| إصلاح تكرار/فوضى ملفات الإعداد | ✅ | مجلد واحد + بروفايل لكل ملف + تطبيع الأسماء |
| إصلاح سباق القراءة | ✅ | `Config.loadProfile` — single-flight + عدّاد جيل |
| إصلاح عدم حفظ تبويب Config | ✅ | حفظ مؤجّل + أزرار حفظ/إعادة تحميل/حذف |

---

## 2.5 إضافات الإصدار 2.0 / v2.0 additions

كل الميزات القديمة باقية كما هي. الإصدار 2.0 يضيف فوقها وحدات جديدة
تشتغل افتراضياً بحالة آمنة (معظمها مفاتيح off):

| التبويب / الوحدة | الميزات |
|---|---|
| **Combat** — `CombatPro` | محرك قتال متعدد الأنماط (Nape Orbit, Behind-Neck Lock, Bezier Strike, Hit and Run, Aerial Dive) مع سلايدرز half-radius/elevation/pitch/velocity، استهداف ذكي (Bosses > Abnormals > Crawler/Runner > أقل HP > أقرب)، توقع سرعة الناب، Auto Crit، Auto Dodge، Anti-Ragdoll، Fall Protection، تبديل النصل |
| **Raids** — `RaidSolver` | State machine لكل المودات (Aberrant/Colossal/Armored/Attack Titan raids، Escort، Endless، Story) مع مراحل البوس، تفادي المشاريع/الصخور، الهروب من AoE، تنظيف المنions، والذهاب لمحطات الإمداد |
| **Shifter** — `Shifter` | تحول تلقائي عند العتبة، Skill rotation مع تتبع الـ cooldown، قفل nape/boss في وضع التيتان، Eject/Re-shift، توزيع ستات وبريسِتات (Full DMG, Balanced, Crit/Speed) وAwakening/Resonance |
| **Farming / Gacha/Gear** — `Economy` | Auto-quests (daily/weekly/story/side)، battlepass/achievements/event rewards/promo codes، فتح الصناديق، Salvage حسب الندرة، Auto-roll مع فلاتر (keywords/families/clans) وحد أقصى للـ spins، Craft/Upgrade، Equip best loadout |
| **Config / Farming** — `AfkLoop` | لوب AFK كامل: إنشاء/دخول لوبي، Auto Next/Retry، جمع الدروبات، Anti-Stuck، تخطي "Are you still playing?"، Anti-idle، Auto-Rejoin، Server Hopper |
| **Macros** — `MacroRecorder` + `TaskSequencer` | تسجيل الأسهم/الريموتات/مفاتيح الكيبورد وحفظها وإعادة تشغيلها، طابور مهام مرتب (Raids:10, Claim, Roll, Hop) مع `queue_on_teleport` للحفاظ عليه بعد الانتقال |
| **Visuals** — `Visuals` + `Telemetry` | ESP/Chams/Tracers (titans, napes, bosses, danger zones, stations, drops, players) وHUD حي (kills/min، متوسط وقت الإكمال، XP/Gold/Gems/Drops في الساعة، مدة الجلسة) |
| **Safety** — `Stealth` + `Panic` | Humanizer (jitter، سرعات مقيدة، تأخير بشرط، كاميرا ناعمة)، كشف الأدمن/اللاعبين القريبين (Pause أو Server Hop)، Panic Key يوقف كل حاجة ويرجّع الشخصية ويحذف الواجهة، Discord Webhook للأحداث (rare drops، raid clears، level-ups، disconnect) |
| **Potato** — `Optimizer` | بوتاتو مود من 3 مستويات (تقليل الجزيئات/الظلال، خفض الملامح، تعطيل الريندر + FPS cap مع استرجاع القيمة الأصلية)، GC دوري، مزامنة بين أكثر من نسخة |
| **Diagnostics** — `Watchdog` + `Diagnostics` | كونسول مباشر، State Inspector، Remote Logger، سجل أخطاء، وWatchdog يعيد تشغيل أي لوب واقف تلقائياً |

الواجهة اتقسمت لتبويبات: Combat, Raids, Shifter, Farming, Gacha/Gear, Macros,
Visuals, Safety, Config, Diagnostics — مع بحث مباشر (كل الكلمات في أي ترتيب،
عدّاد نتايج على كل تبويب، وزر مسح)، tooltips، keybinds قابلة للتغيير، ثيمات،
بروفايلات JSON، وpresets جاهزة (Legit/Stealth, Speed-Farm, Raid-Carry, Full-AFK,
Potato-AFK). زرار X بيخفي النافذة ويسيب زر TekkFarm Menu على الشاشة لفتحها تاني
(مفيد للموبايل)، سحب شريط العنوان بيحرك النافذة والدبل كليك بيرجّعها للنص،
والسلايدر بيقبل كتابة قيمة رقمية مباشرة بالضغط على الرقم. في تبويب Config
زرار Reset all settings to defaults (بضغطتين) وزرار Delete profile (بضغطتين)،
وفي Visuals زرار Reset menu layout وزرار Switch to next theme. البحث في تبويب
من غير نتائج بيقولك أنهي تبويبات فيها نتائج، والضغط على السطر ده بينقلك لأول
تبويب فيه نتائج، وEscape بيمسح البحث وهو شغال. عنوان أي قسم بيتقفل ويتفتح
بالضغط عليه، والسلايدر له مساحة لمس أكبر على الموبايل.

---

## 2.6 إضافات الدورة 2 / Cycle 2 additions

دورة تطوير ثانية أضافت 63 إعداد جديد (إجمالي 230 مفتاح كلها مربوطة بالواجهة)
بدون تغيير أي ميزة قديمة:

* **CombatPro**: Combo rhythm (ComboLength, ComboInterval)، LungeDodge مع ThreatHorizon، AutoParry، TargetHysteresis، LowHpRetreat.
* **RaidSolver**: RaidEnrageGuard مع مسافة الطيران، RaidPhaseAlerts، ذاكرة محطات الإمداد مع Cooldown، RaidEvacHold، RaidScanInterval.
* **Shifter**: ShifterBurstOnAwaken، توقع الجيج (ShifterGaugePredict, ShifterGaugeAt, ShifterTransformLead)، Eject حسب الصحة (ShifterEjectHp).
* **Economy**: RollSessionLimit، RollStopMemories، Equip بعد الـ roll، SalvageKeepKeywords، UpgradePriority.
* **AfkLoop**: HopPingCheck + MaxPing، HopCooldown، RejoinBackoff + RejoinMaxAttempts، DropMagnetRadius.
* **Macros/Sequencer**: MacroSpeed، MacroSmooth + MacroSmoothTime، TaskRetryLimit، TaskContinueOnError، شروط `If:<Setting>` و `IfNot:<Setting>`.
* **UI/Telemetry**: UiOpacity، UiCompact، HudShowRates، HudShowClearTime، HudLock.
* **Visuals**: EspMaxDistance، EspDistanceLabels، EspCurrentTarget، WaypointBeacon (يتبع الـ waypoint التالي للماكرو).
* **Stealth/Panic/Webhook**: ProximityWhitelist، HumanizeMaxSpeed، WebhookMention + WebhookMentionOnRare، PanicRestoreCamera.
* **Optimizer**: AutoPotato + AutoPotatoFps + AutoPotatoHold، KeepEffects، GcAggressive.
* **Watchdog/Diagnostics**: WatchdogMaxRestarts، WatchdogStallAlerts، DiagnosticsBuffer، زر Export report و `Diagnostics.export()`.
* **Config Schema v2**: ترحيل تلقائي للملفات القديمة (ملء المفاتيح الناقصة، إصلاح الأنواع، الحفاظ على القوائم والـ keybinds والمفاتيح غير المعروفة) مع نسخة احتياطية في `AOTRSuite/configs/backups/` (غير معروضة كبروفايلات).
* **Presets معزولة**: تبديل الـ preset يعيد مفاتيح الـ presets كلها لقيمها الافتراضية قبل التطبيق، فما تنتقلش إعدادات Raid-Carry أو Full-AFK لـ Legit/Stealth.
* **Raid enrage guard حقيقي**: أثناء طيران البوس المغضب، `Farm` يوقف الحركة، `Combat` يوقف الهجمات، و`CombatPro` يستسلم للـ RaidSolver.
* **Ping آمن للعميل**: `AfkLoop.currentPing` يقرأ عبر `GetValueString` مع fallback على `Player:GetNetworkPing()` بدل `GetValue` المحظور على العملاء.
* **البوابة أشد**: `check.ps1` يتحقق أن كل مفتاح مربوط فعلاً بـ `create*/register` (مع كشف التكرار) مش مجرد نص موجود في `Hub.lua`، واختبار boot حقيقي للنسخة standalone بعد إيقاف أول suite.

---

## 2.7 لوحة الأدمن للمالك / Owner Admin panel

لوحة **Admin** تظهر لحساب واحد فقط هو المالك (أنت). أول حساب يضغط
"Claim owner (this account)" في تبويب Config يربط اللوحة بمعرّف Roblox ID بتاعه
في `AOTRSuite/owner.json`. من بعد كده أي حساب تاني (حتى على نفس الجهاز) مش
هيشوف التبويب، وكل أمر في اللوحة يتحقق من المالك تاني قبل ما ينفّذ. عشان تنقل
الملكية لحساب تاني: زر "Release owner lock" مرتين أو أمر `release confirm`
ثم Claim من الحساب الجديد. اللوحة تحتاج executor فيه قراءة/كتابة ملفات.

تثبيت المالك لحساب أو أكثر: الثابت `PINNED_OWNER_IDS` جوه `src/Features/Admin.lua`
مضبوط افتراضياً على `11106557187, 9268499163` (الحساب الأساسي وحساب الاختبار).
التثبيت ده يشتغل قبل أول Claim، فالحسابين هما المالك دايماً على أي جهاز، وأي حساب
تاني لا يقدر ياخد الملكية ولا يلغي التثبيت، وإعداد محفوظ مش يقدر يلغيه. لو مسحت
الثابت، اللوحة تقرأ إعداد `AdminPinnedOwnerId` من تبويب Config (Owner lock) أو ملف
البروفايل، ثم ملف `AOTRSuite/owner.pin`. الإعداد والملف يقبلوا رقم واحد أو قائمة
أرقام مفصولة بفاصلة، وترجع لوضع `owner.json` لما يكونوا فاضيين.

اللي جوه تبويب Admin:

* **Server**: Job ID وPlace ID وعدد اللاعبين والـ ping ومدة التشغيل والـ executor والبروفايل، مع زر Copy Job ID وCopy server info.
* **Players**: قائمة اللاعبين المتصلين (الاسم، الـ ID، الصحة، المسافة) مع Teleport to player، Spectate player، Stop spectating.
* **Teleport**: Teleport to coordinates وCopy my coordinates.
* **Remote spy**: وحدة `RemoteSpy` جديدة تسجل الـ remote calls الصادرة (أحدث أولاً، ترتيب أكثر الاستدعاءات، تصدير لـ `AOTRSuite/logs/remote-spy-*.txt`) مع `AdminRemoteSpy` و`AdminSpyBuffer`. كل دوال الـ spy العامة (list/summary/export/count/isEnabled/setEnabled/clear) ترفض أي حساب مش المالك، والقائمة والملخص ما بيتسربوش بعد الـ release.
* **Master switches**: زر Enable all automation يفعّل كل ميزات الأوتوميشن بضغطة (بما فيها AutoRoll وAutoSalvage وAutoCraft وAutoUpgradeGear وAutoEquipBest وAutoServerHop وAutoRejoin وBuyBoosts وAutoPotato وأوامر الـ Waves)، وDisable all automation يوقفها كلها. خيارات إيذاء النفس (`AutoWaveDie`, `StreakDie`, `LeaveIfMorePlayers`) تفضل مقفولة دايماً.
* **Command console**: أوامر: `help, owner, info, players, coords, tp <x> <y> <z>, tpto <player>, spectate <player> / unspectate, beacon <x> <y> <z> | beacon off, farm on|off, esp on|off, spy on|off|clear|export|status, everything on|off, set <Setting> <value>, config [name], save, reload, export, ui, hop confirm, rejoin confirm, panic confirm, release confirm`. أمر `set` يغيّر أي إعداد من الـ 380 إعداد.
* **Admin settings**: `AdminRemoteSpy` (افتراضي off)، `AdminSpyBuffer` (200)، `AdminTeleportOffset` (4 studs)، `AdminConfirmRisky` (true = الأوامر الخطرة تحتاج كلمة confirm).

أول تشغيل: افتح Config ← Owner lock ← Claim owner (this account). بعدها هيتفتح
تبويب Admin ويظهر مكانه في الواجهة.

الـ release بينضّف الجلسة: بيرجّع الكاميرا، بيوقف الـ spectate، بيقفل الـ spy
وبيفرّغ البافر، وبيمسح الهيستوري وآخر مخرجات. الـ spectate بيتابع الهدف لو
اتعمل له respawn، وبيتوقف لوحده لو الهدف خرج من السيرفر. بعد الـ release أي
حساب تاني مش هيقدر يقرأ بيانات السيرفر أو اللاعبين أو الـ spy.

---

## 2.8 إضافات الدورة 3 / Cycle 3 additions

دورة تطوير ثالثة أضافت 145 إعداد جديد، مع إعداد `AdminPinnedOwnerId` (إجمالي 380 مفتاح، كلها مربوطة بالواجهة)
مع الحفاظ على كل الميزات القديمة. الإعدادات الجديدة كلها off أو محايدة افتراضياً:

* **Combat**: GasGuard + GasRefillPercent، InfiniteStamina، DashAssist + DashBoost، CounterAttack + CounterWindow + CounterDamage، PredictionAccel + PredictionMaxLead، OrbitDirection + OrbitFlipInterval، FinishTargetHp.
* **Raids**: RaidStageMachine، RaidBossProfiles، RaidWeakPointOrder، RaidBurstWindow، RaidColossalRadius، RaidAberrantRange، RaidSmartEvac، RaidLeadDodge + RaidLeadTime، RaidEscortDefense + RaidEscortRadius، RaidWaveTracker، RaidMechanicTimers، RaidHardenedWarn، RaidSupplyChoice.
* **Shifter**: ShifterCycle + ShifterCycleDelay، ShifterOpener، ShifterSaveForBoss + ShifterBossPhaseHp، ShifterBossScore + ShifterBossLockRange، ShifterTreePlan + ShifterTreeMaxClicks، ShifterCustomStats + ShifterStatClicks، StatPreset الجديد Tank و Speed، ShifterMasteryRetryLimit، ShifterComboTrigger + ShifterComboWindow.
* **Economy / Claim**: RollSessionStats + RollHistoryLimit، ChestBatchLimit + ChestStopKeywords، SalvageDupesOnly + SalvageMaxPerPass، UpgradeMaxPerPass + UpgradeStopLevel، EquipSmartScore + EquipMaxPerPass، ClaimOrder، BattlePassAutoSweep.
* **AfkLoop / AutoStart**: SmartHopScoring + HopPingWeight، HopAvoidVisited + HopBlacklistMinutes + HopBlacklistSize، RejoinTarget، NextStagePolicy، DropSweepCount + DropMagnetStrength، IdleNudge + IdleNudgeInterval، HopOnLowPlayers + HopMinPlayers، LobbyPreset.
* **Macros / TaskSequencer**: MacroPlaybackMode، MacroCheckpoint، MacroRecordKeys، MacroRecordActionsOnly، MacroWaypointSpacing، TaskTimeoutScale، TaskRetryDelay، TaskPersistProgress، إعادة تسمية/نسخ/تصدير/استيراد الماكرو، تحرير الـ waypoints والأكشنز، Repeat:<n>:<Task> و Parallel:<A>|<B> و @<seconds>.
* **FallbackUI / Telemetry**: بحث v2، ثيمات Neon و Amoled و Sunset، tooltips v2، UiNotifyHistory + UiToastLimit، UiRememberLayout + UiWindowGeometry، HudShowBests + HudShowTotals + HudScale + HudOpacity + HudRememberPosition + HudPosition، Telemetry.reset/clearHistory/history.
* **Visuals**: EspChams + EspChamsMode + EspChamFill، EspHealthBars، EspThreatArrows + EspArrowRange، EspTracerOrigin، EspTracerColor + EspColorTitans/Bosses/Napes/Drops، WaypointPath، CameraFov + CameraMaxZoom + CameraOrbit + CameraOrbitRadius + CameraOrbitSpeed + CameraOrbitHeight.
* **Safety / Webhook / Panic**: ReactionDelayMin، HumanizeBurstChance + HumanizeBurstDuration، HumanizeBreakEvery + HumanizeBreakLength، ProximityStaffOnly + ProximityScanInterval + ProximityAlertCooldown + ProximityHopCooldown + ProximityChatMemory، WebhookQueueSize + WebhookRetries + WebhookRetryDelay + WebhookSummary + WebhookSummaryInterval، PanicHoldTime + PanicRejoin + PanicDisableAll + PanicRestoreCharacter + PanicAuditLog.
* **Optimizer**: RamGuard + RamLimitMb، AdaptiveQuality + AdaptiveQualityFps + AdaptiveQualityHold، LodOptimize، TerrainOptimize، LightingOptimize، ExtraEffectClasses.
* **Watchdog / Diagnostics**: WatchdogBackoff + WatchdogBackoffMax، WatchdogAutoRecover + WatchdogRecoverDelay، DiagnosticsGroupErrors، DiagnosticsAutoExport + DiagnosticsAutoExportAfter، RemoteLogFilter، DebugConsole، InspectMaxLines.
* **Presets**: قيم جديدة لدعم الدورة 3 في Legit/Stealth و Speed-Farm و Raid-Carry و Full-AFK و Potato-AFK.

الـ build فيه 37 module، وtools/test.lua فيه 230 اختبار، والبوابة فيها 25 مجموعة اختبار
(منها tools/evolution_checks/cycle3.lua). حجم dist/AOTR.lua 1109.5 KB
و dist/AOTR-standalone.lua 914.7 KB.

---

## 2.9 إضافات الدورة 4 / Cycle 4 additions

دورة تطوير رابعة أضافت 30 إعداد جديد (إجمالي 410 مفتاح، كلها مربوطة بالواجهة
وبالـ presets) مع إصلاحات لـ 15 مشكلة:

* **Combat / Farm**: `SpearBossOnly`، `NapeExtendSize`، `CritDamage`، `AutoDodgeIgnoreTarget`، `TargetMaxDistance`. إصلاحات: `clearTarget` مابقاش يعلّم التيتان الحقيقي ميت، `FinishTargetHp` بقى شغال مع `TargetHysteresis = 0`، `registerBossLimbs` بقى له rate limit وبيحترم Damage Extender، `Reload.perform` بيحترم `force` وبيعد الضربات من `Combat.state.slashCount`.
* **Raids / Shifter / Waves**: `RaidTargetStick`، `RaidWeakPointDamage`، `RaidStageAlerts`، `ShifterCycleMaxAttempts`، `ShifterMasteryDelay`، `WavesAnnounceWave`، `WavesActionInterval`، `WavesBlessingMaxRolls`. إصلاحات: `TargetPriority` بيرجع بعد ما `TargetBoss` يتقفل، عدّاد الموجة بيقرأ لابل فيه رقم، `cycleAttempts` بيعد الضغطات الحقيقية، سبب الـ eject الصح.
* **Economy / Claim / Boosts / AfkLoop / AutoStart**: `BoostBuyInterval`، `BoostBuyLimit`، `RollStopPause`، `SalvageMinLevel`، `AutoStartFailLimit`، `ClaimCooldown`. إصلاحات: Boosts بيقف وقت الـ panic والـ pause والمهمة، anti-stuck شغال مع Kaitun، أزرار Claimed/Locked مش بتتضغط، Unequipped مش بتتحسب equipped، promo code مايتعلّمش tried غير بعد ضغطة فعلية.
* **Macros / Optimizer / Watchdog / Visuals**: `MacroLoopDelay`، `TaskLoopLimit`، `OptimizerScanInterval`، `WatchdogErrorLimit`، `EspTracerBossesOnly`. إصلاحات: شروط If المتسلسلة AND، `validate` بيكشف أسماء الإعدادات الغلط، `start` بيرفض الطابور الغلط، `WatchdogBackoff` بيأجل إعادة التشغيل فعلاً، `Macro.duplicate` مش بيكتب فوق ماكرو موجود.
* **Stealth / Webhook / Panic / Telemetry**: `StealthHeatDecay`، `StealthHeatHopAt`، `StealthAlertToast`، `WebhookGlobalCooldown`، `WebhookKindCooldown`، `PanicHistoryLimit`. إصلاحات: Alert بيرجّع AutoFarm، destroy بيقفل الـ pause، سحب الـ HUD بيقف لو زر الماوس اتفك أو الـ HUD اتقفل.
* **الاختبارات**: 5 runners جديدة (`cycle4_combat` 32، `cycle4_raids` 48، `cycle4_economy` 30، `cycle4_macros` 37، `cycle4_safety` 41)، `tools/test.lua` 274 اختبار، البوابة 30 مجموعة اختبار و410 مفتاح مربوط.

---

## 3. بنية المشروع / Project layout

```
C:\AOTR-Script\
├─ dist\AOTR.lua              # البناء النهائي (ما يُلصق في الـ executor)
├─ dist\loader.lua            # لودر loadstring (URL ثم ملف محلي)
├─ dist\loadstring-snippets.txt # كل صيغ loadstring جاهزة
├─ src\                       # المصادر (مقاسّة)
│  ├─ main.lua                # نقطة الدخول: يبني Ctx ويشغّل اللوبات
│  ├─ Loader.lua              # منطق اللودر (dist\loader.lua يُولَّد منه)
│  ├─ Config.lua              # المخطط + متجر البروفايلات
│  ├─ Remotes.lua             # الوصول لواجهة السيرفر POST/GET
│  ├─ GameUI.lua              # مسارات واجهة اللعبة + البحث بالكلمات
│  ├─ Targets.lua             # اكتشاف التيتان والتصنيف واستبعاد المستثنى
│  ├─ Stats.lua               # العملات (Gems, Canes, Pumpkins, ...)
│  ├─ Safety.lua              # مؤقت الأمان
│  ├─ Webhook.lua             # تقارير Discord
│  ├─ Util.lua                # أدوات مشتركة
│  ├─ Core.lua                # مساحة الأدوات المشتركة (vec math, tween, rate limiter, ...)
│  ├─ Hub.lua                 # بناء الواجهة (Rayfield ثم FallbackUI)
│  ├─ FallbackUI.lua          # واجهة مدمجة (بحث، resize، themes، minimize)
│  ├─ Visuals.lua             # ESP / Tracers / Danger zones
│  ├─ Telemetry.lua           # HUD الإحصائيات الحية
│  ├─ Watchdog.lua            # إشراف وإعادة تشغيل اللوبات
│  ├─ Diagnostics.lua         # سجل الأخطاء + الكونسول + State Inspector
│  └─ Features\               # Farm, Combat, Reload, Claim, Boosts, AutoStart,
│                             # Waves, ShadowBan, CombatPro, RaidSolver, Shifter,
│                             # Economy, AfkLoop, MacroRecorder, TaskSequencer,
│                             # Stealth, Panic, Optimizer, Admin, RemoteSpy
├─ vendor\                    # Rayfield (Sirius Software Ltd, Apache-2.0)
├─ tools\                     # build.ps1, check.ps1, test.lua, robloxmock.lua, agent_checks\, evolution_checks\
├─ CHANGELOG.md               # سجل التغييرات
└─ upstream\                  # مراجع البحث (غير منشورة في المستودع)
```

### أوامر التطوير

```powershell
powershell -ExecutionPolicy Bypass -File tools\build.ps1   # بناء dist + AOTR.lua في الجذر
powershell -ExecutionPolicy Bypass -File tools\check.ps1    # البوابة الكاملة: فحص + ثوابت + 30 مجموعة اختبار (37 module و410 مفتاح إعداد)
tools\luau\luau.exe tools\test.lua                          # 274 اختبار (منها End-to-end و Rayfield و standalone و Admin)
tools\luau\luau.exe tools\evolution_checks\chaos.lua        # 64 اختبار فوضى (respawn, teleport, panic, config)
tools\luau\luau.exe tools\evolution_checks\cycle3.lua       # 107 اختبار دورة 3 (lifecycle + chaos)
tools\luau\luau.exe tools\agent_checks\agent1.lua            # فحوصات الوحدات (27 runner)
```

**مهم:** الاختبارات تشمل تشغيل **الحزمة الحقيقية** (`dist/AOTR.mod.lua`) تحت
محاكي لـ Roblox API (`tools/robloxmock.lua`)، عشان الأخطاء اللي بتحصل جوه
اللعبة بس (زي `TextLabel` مالهاوش حدث `InputBegan`) تتكشّف قبل النشر.

---

## 4. نظام الإعدادات / Config system

* مجلد واحد: `AOTRSuite/configs/<profile>.json` + `AOTRSuite/active.txt`.
* البروفايل يتعرف عليه باسم **مطبّع** (`farm one` = `FarmOne`)، فلا تتكرر
  الملفات ولا تتناثر في مجلدات مختلفة.
* الكتابة **ذرّية**: تُكتب ملفاً مؤقتاً ثم تُستبدل، فلا يتبقّى ملف ناقص.
* القراءة **single-flight**: أي قراءة تبدأ أثناء قراءة أخرى تُنتظر بدل
  التنافس (إصلاح سباق القراءة).
* الحفظ مؤجّل 1.5 ثانية بعد آخر تعديل، فسحب السلايدر لا يكتب 100 ملف.
* **Schema v2**: الملفات القديمة تُرحَّل تلقائياً (مفاتيح ناقصة من الـ defaults،
  إصلاح الأنواع، الحفاظ على القوائم والـ keybinds والمفاتيح الإضافية) مع نسخة
  احتياطية في `AOTRSuite/configs/backups/<profile>-v1.json`.

---

## 5. ما تم التحقق منه من داخل اللعبة / Verified game internals

بُنيت الوحدات على هذه الحقائق (من سكريبتات AOTR متاحة علناً + كود Tekkit Hub):

**الـ Remotes** — `ReplicatedStorage.Assets.Remotes.POST` (و`GET`):

```lua
POST:FireServer("Attacks", "Slash", true)
POST:FireServer("Attacks", "Slash_Release")
POST:FireServer("Attacks", "M1")
POST:FireServer("Hitboxes", "Register", <BasePart>, <damage>, <crit>)
POST:FireServer("S_Equipment", "Spears", "Fire", <Vector3>)
POST:FireServer("Attacks", "Spears", <Vector3>)
POST:FireServer("S_Equipment", "Refill")   -- Equipment / Character / Attacks
```

**التيتان** — `workspace.Titans`، والـ hitbox في `Hitboxes.Hit.Nape`
(أو `Hitboxes.Nape`، أو أي جزء باسم `nape`/`weakpoint`/`core`).

**واجهة اللعبة**

```
PlayerGui.Interface
  .Title_Screen.Slots.<A-D>.Select_<A-D>     .Title_Screen.Buttons.Play
  .Warning.Prompt.Main.No
  .Missions.Prompt.Selection.Missions
  .Missions.Missions.Main.Maps.Maps.<Map>_Missions
  .Missions.Missions.Main.Info.Main.Buttons.Creation_Missions
  .Missions.Info.Main.Info.Modifiers.Modifiers_Buttons
  .Missions.Info.Main.Info.Modifiers.Options.<Modifier>
  .Missions.Info.Main.Info.Main.Info_Buttons.Begin
  .Rewards.Main.Info.Main.Buttons.Retry | Leave_2
  .HUD.Main.Top["7"].Blades.Inner.Bar.Gradient
  .HUD.Main.Top["7"].Gas.Inner.Bar.Gradient
```

الخرائط: `Chapel, Docks, Forest, Outskirts, Shiganshina, Stohess, Trost, Utgard`.
الصعوبات: `Easy, Normal, Hard, Severe, Aberrant, Freedom` + `Hardest (w/ Freedom)`.

> ملاحظة: كل ما يخص واجهة اللعبة يُبحث **بالكلمات** (اسم الزر/نصّه) مع
> مسار مباشر كخطة أول، فإذا غيّرت اللعبة مساراتها لا يتعطّل السكربت.
> نداءات السيرفر تُخزَّن "المحرك" على شكل مرشّحات (`Remotes.postAny`)،
> وأول صيغة تنجح تُحفظ للجلسة القادمة.

---

## 6. حدود معروفة / Known limitations

* نداءات السيرفر أعلاه مأخوذة من سكريبتات منشورة؛ إن غيّر المطوّر
  أسماء الـ categories، ستتوقف بعض الميزات حتى تُحدَّث (`src/Remotes.lua`).
* **Auto Claim / Daily Reward / BoostPurchaseCurrency** تعمل بالضغط على
  أزرار الواجهة، لا بــ remote — لذلك تعمل فقط داخل اللوبي (المكافآت
  تُمنح في اللوبي). خيار `ItemtoBuyWith` يحتاج فتح المتجر يدوياً مرة
  واحدة حتى تظهر خيارات العملة.
* **Safety Timer** يعتمد على مؤقت الـ HUD؛ إن أخفت اللعبة المؤقت يُستخدم
  قياس زمني بديل (والمؤقت يبقى 30 ثانية على الأقل).
* السكربت يحتاج executor يدعم: `writefile/readfile` (اختياري للحفظ)،
  `VirtualInputManager` (الضغط على أزرار اللعبة)، `http.request`
  (اختياري للويبهوك).

---

## 7. المصادر / Sources

| المصدر | الاستخدام |
|---|---|
| `zerunquist/tekkithub` | Tekkit Hub — مخطط `TekkitConfig` |
| `quoc12092008/Chui1209` | جدول إعدادات Tekkit كامل |
| `Haianhdrso1/vps` | بروتوكول `POST`/`GET` وبنية التيتان |
| `JustLevel/working-newbie` | مراجع AOTR إضافية |
| `SiriusSoftwareLtd/Rayfield` | واجهة المستخدم (Apache-2.0) |
| `CandyFursona/AoT-Script` | مسارات HUD وواجهة المكافآت |

النسخ الأصلية محفوظة في `upstream/` محلياً، وهي **غير منشورة** في هذا
المستودع لأنها مشاريع أخرى.

---

## 8. تنبيه

استخدام سكربتات الـ executor مخالف لشروط Roblox وقد يؤدي حظر الحساب.
استخدم حساباً بديلاً للتجربة. المسؤولية عن استخدامك على عاتقك.

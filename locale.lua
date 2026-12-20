-- Each row holds Simplified Chinese, Traditional Chinese, English, Japanese and German.
local function language()
  local ok, cfg = pcall(function()
    return sjson.decode(file.getcontents("/sd/apps/settings.json"))
  end)
  if not ok or type(cfg) ~= "table" then return "zh-CN" end
  local tag = tostring(cfg.language or cfg.locale or cfg.lang or "zh-CN"):lower():gsub("_", "-")
  local prefix = tag:match("^[^-]+")
  if prefix == "zh" then
    local traditional = tag:match("^zh%-tw") or tag:match("^zh%-hant") or tag:match("^zh%-hk") or tag:match("^zh%-mo")
    return traditional and "zh-TW" or "zh-CN"
  end
  if prefix == "ja" or prefix == "de" then return prefix end
  return "en"
end

local columns = { ["zh-CN"]=1, ["zh-TW"]=2, en=3, ja=4, de=5 }
local rows = {
  {"场景", "場景", "Scene", "シーン", "Szene"},
  {"造型", "造型", "Look", "衣装", "Stil"},
  {"散步", "散步", "Walk", "散歩", "Spaziergang"},
  {"钓鱼", "釣魚", "Fishing", "釣り", "Angeln"},
  {"捉老鼠", "抓老鼠", "Chase", "ネズミ捕り", "Mäusejagd"},
  {"奋斗", "專注", "Focus", "集中", "Fokus"},
  {"原味", "原味", "Classic", "いつもの猫", "Klassisch"},
  {"艺术家", "藝術家", "Artist", "画家", "Künstler"},
  {"酷猫", "酷貓", "Cool cat", "クール猫", "Coole Katze"},
  {"科学家", "科學家", "Scientist", "科学者", "Forscher"},
  {"宇航员", "太空人", "Astronaut", "宇宙飛行士", "Astronaut"},
  {"学生猫", "學生貓", "Student", "学生猫", "Schüler"},
  {"敲一下换装，左右键切换场景", "敲一下換裝，左右鍵切換場景", "Tap to dress up, left/right for scenes", "タップで着替え、左右でシーン変更", "Tippen für Kleidung, links/rechts für Szenen"},
  {"单敲追虫，双敲钓鱼", "單敲追蟲，雙敲釣魚", "Tap to chase bugs, double tap to fish", "1回で虫を追い、2回で魚を釣る", "1× Insekten jagen, 2× angeln"},
  {"敲一下放出老鼠", "敲一下放出老鼠", "Tap to release a mouse", "タップでネズミを放す", "Tippen für eine Maus"},
  {"单敲选时长，双敲开始", "單敲選時間，雙敲開始", "Tap for minutes, double tap to start", "1回で時間設定、2回で開始", "1× Dauer wählen, 2× starten"},
  {"双敲暂停或继续，长按上键重置", "雙敲暫停或繼續，長按上鍵重設", "Tap twice to pause/resume, hold Up to reset", "2回で一時停止・再開、上長押しでリセット", "2× Pause/Weiter, oben halten für Reset"},
  {"发呆", "發呆", "Idle", "休憩", "Ruhe"},
  {"睡觉", "睡覺", "Sleeping", "睡眠", "Schläft"},
  {"跳跃", "跳躍", "Jumping", "ジャンプ", "Springt"},
  {"学习", "學習", "Studying", "勉強", "Lernt"},
  {"追赶", "追趕", "Chasing", "追跡", "Jagt"},
  {"待开始", "待開始", "Ready", "待機中", "Bereit"},
  {"专注中", "專注中", "Focusing", "集中中", "Fokus"},
  {"已暂停", "已暫停", "Paused", "一時停止", "Pause"},
  {"已完成", "已完成", "Done", "完了", "Fertig"},
  {"喵～", "喵～", "Meow!", "にゃん！", "Miau!"},
  {"画一笔！", "畫一筆！", "Let's paint!", "絵を描こう！", "Mal mit!"},
  {"酷！", "酷！", "Cool!", "かっこいい！", "Cool!"},
  {"让我算算～", "讓我算算～", "Let me calculate...", "計算しよう！", "Ich rechne mal..."},
  {"目标：星辰大海！", "目標是星辰大海！", "To the stars!", "星を目指そう！", "Zu den Sternen!"},
  {"再看五分钟书～", "再看五分鐘書～", "Five more minutes!", "あと5分読もう！", "Noch fünf Minuten!"},
  {"等等，我还在追呢！", "等等，我還在追呢！", "Still chasing!", "まだ追いかけてるよ！", "Bin noch dran!"},
  {"咦？蝴蝶！", "咦？蝴蝶！", "A butterfly!", "チョウだ！", "Ein Schmetterling!"},
  {"蜻蜓！等等我！", "蜻蜓！等等我！", "Wait, dragonfly!", "トンボ、待って！", "Warte, Libelle!"},
  {"咬钩了！收线——", "咬鉤了！收線！", "Got a bite!", "かかった！", "Einer beißt an!"},
  {"别急，这只我马上抓到！", "別急，快抓到了！", "Almost got it!", "もう少し！", "Fast geschafft!"},
  {"有老鼠！冲啊——", "有老鼠！衝啊！", "After that mouse!", "ネズミだ！", "Eine Maus!"},
  {"加油，你是最棒的！", "加油，你是最棒的！", "You can do it!", "できるよ！", "Du schaffst das!"},
  {"再坚持一下！", "再堅持一下！", "Keep going!", "あと少し！", "Weiter so!"},
  {"专注！专注！", "專注！專注！", "Focus!", "集中！", "Konzentrier dich!"},
  {"奋斗猫绝不认输！", "奮鬥貓絕不認輸！", "Never give up!", "あきらめない！", "Nie aufgeben!"},
  {"暂停一下", "暫停一下", "Take a break", "ひと休み", "Kurze Pause"},
  {"继续专注！", "繼續專注！", "Back to work!", "再開！", "Weiter geht's!"},
  {"开始专注！", "開始專注！", "Let's focus!", "集中しよう！", "Los geht's!"},
  {"专注 %d 分钟", "專注 %d 分鐘", "%d minutes", "%d分間", "%d Minuten"},
  {"散散步，伸个懒腰～", "散散步，伸個懶腰～", "Time for a stroll!", "散歩しよう！", "Zeit für einen Spaziergang!"},
  {"坐岸边钓个鱼吧～", "坐岸邊釣個魚吧～", "Let's go fishing!", "釣りに行こう！", "Gehen wir angeln!"},
  {"老鼠出没，准备冲！", "老鼠出沒，準備衝！", "Ready to chase!", "ネズミを探そう！", "Bereit zur Jagd!"},
  {"专注开始，加油！", "專注開始，加油！", "Stay focused!", "がんばろう！", "Bleib dran!"},
  {"喵～网页那边好呀！", "喵～網頁那邊好呀！", "Hi from the web!", "ネットからこんにちは！", "Hallo aus dem Netz!"},
  {"没追上，回岸边继续钓～", "沒追上，回岸邊繼續釣～", "Back to the bank!", "岸に戻ろう！", "Zurück ans Ufer!"},
  {"继续钓鱼～", "繼續釣魚～", "Back to fishing!", "また釣ろう！", "Weiter angeln!"},
  {"跑掉了…下次一定！", "跑掉了…下次一定！", "It got away!", "逃げちゃった！", "Entwischt!"},
  {"抓到啦！", "抓到啦！", "Got it!", "捕まえた！", "Erwischt!"},
  {"钓到啦！今晚有鱼吃！", "釣到啦！今晚有魚吃！", "Caught a fish!", "釣れた！", "Ein Fisch!"},
  {"Zzz…", "Zzz…", "Zzz...", "Zzz…", "Zzz..."},
  {"时间到！辛苦啦", "時間到！辛苦啦", "Time's up. Well done!", "お疲れさま！", "Geschafft!"},
}

local function translator(tag)
  local dictionary = {}
  for _, row in ipairs(rows) do dictionary[row[1]] = row[columns[tag] or 3] end
  return function(text) return dictionary[text] or text end
end
return {language = language(), translator = translator}

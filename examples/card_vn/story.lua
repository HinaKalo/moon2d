-- The script. Plain data: speakers, text, choices with story conditions and actions.
-- `bg` and `show` are custom node fields the VN scene reads (dialogue keeps unknown fields).
return {
  start = { bg = "street", speaker = "旁白", text = "雨停了。巷子尽头，一盏灯笼还亮着——「月下茶馆」。", next = "enter" },
  enter = { bg = "teahouse", show = "lin", speaker = "林掌柜", text = "这么晚了还有客人？进来坐吧，水刚开。", next = "ask" },
  ask = { speaker = "林掌柜", text = "想喝点什么？", choices = {
    { text = "龙井，清淡一点。", next = "longjing", actions = { { "inc", "affinity", 1 } } },
    { text = "最浓的普洱。", next = "puer" },
    { text = "我其实是来下战书的。", next = "challenge", actions = { { "tag", "rude" } } },
  } },
  longjing = { speaker = "林掌柜", text = "好眼光。今年的新茶，香得很。", next = "story" },
  puer = { speaker = "林掌柜", text = "普洱？客官今晚怕是不打算睡了。", next = "story" },
  story = { speaker = "林掌柜", text = "听说城里来了个「茶牌」高手，专挑茶馆比试。输了的，招牌就要摘下来。", next = "worry" },
  worry = { branch = {
    { cond = "affinity >= 1", next = "worry_kind" },
    { next = "worry_plain" },
  } },
  worry_kind = { speaker = "林掌柜", text = "……你看起来像个懂茶的人。能帮我挡一挡吗？", next = "duel_intro" },
  worry_plain = { speaker = "林掌柜", text = "你要是会玩茶牌，就帮帮忙吧。", next = "duel_intro" },
  challenge = { speaker = "林掌柜", text = "原来是你！好，那就用茶牌说话。", next = "duel_intro" },
  duel_intro = { show = "rival", speaker = "茶客", text = "我来了。规矩照旧：三局两胜……不，一局定胜负！", next = "duel" },
  duel = { actions = { { "call", "start_duel" } } },
  win = { show = "lin", speaker = "林掌柜", text = "赢了！招牌保住了。", next = "win2" },
  win2 = { branch = {
    { cond = "affinity >= 1 and not rude", next = "end_good" },
    { next = "end_normal" },
  } },
  end_good = { speaker = "林掌柜", text = "以后每晚这壶龙井，都给你留着。", next = "fin" },
  end_normal = { speaker = "林掌柜", text = "谢谢你。茶钱就免了吧。", next = "fin" },
  lose = { show = "rival", speaker = "茶客", text = "承让。这块招牌，我收下了。", next = "lose2" },
  lose2 = { show = "lin", speaker = "林掌柜", text = "……没关系，明天还会有新的茶。", next = "fin" },
  fin = { speaker = "旁白", text = "（完）　按 R 重新开始", next = nil, actions = { { "tag", "finished" } } },
}

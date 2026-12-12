-- The planner, part 2: the goals in the plan window's dropdown.
--
-- G.Catalog(key, profession) lists every goal of a profession: its skill checkpoints and every
-- recipe, each with where it comes from and what it costs (gold or any other currency), in the
-- groups the dropdown shows. That part is quick.
-- G.PlanGoal(plan, id) then works out one goal's plan when it's picked: the cheapest steps to
-- the skill it needs (Planner.lua) and, for a recipe, the steps after that (earn any Merchant's
-- Favor the pattern costs, learn it, get the materials for one, craft it).
-- All the wording the plan window shows is decided here.
--
-- Places: a step that sends you to one particular NPC carries map, x, y and where (its name).
-- A step that any place of a kind will do for carries near = "vendor", "mailbox", "banker",
-- "auctioneer" or "crates" (where crates are handed in); the plan window then points at the nearest one from wherever you're standing.

local _, ns = ...

local P = ns.P
local G = {}
ns.Goals = G

local list, copy, Money, whole = P.list, P.copy, P.Money, P.whole
local floor, max, min = math.floor, math.max, math.min

-- Skill where each rank tops out, and how far before it the next can be trained (Planner.lua).
local RANKS, BAND = P.RANKS, P.RANK_BAND

-- Professions whose skill comes from doing the thing, not from crafting: what you do, and what
-- doing it is called. (By the profession's English name, as Recipes.lua has it.)
local GATHERING = { Fishing = { "Fish", "fishing" }, Skinning = { "Skin", "skinning" },
  Herbalism = { "Gather herbs", "gathering herbs" }, Mining = { "Mine", "mining" } }

-- Professions whose every list is split under the profession window's own headings (food by
-- its buff). Elsewhere only "Recipes you know" is.
local BY_CATEGORY = { Cooking = true }

-- What a tier of gear is called, by the slot the item goes in.
local SLOT_NAMES = { INVTYPE_HEAD = "Head", INVTYPE_SHOULDER = "Shoulders", INVTYPE_CHEST = "Chest",
  INVTYPE_ROBE = "Chest", INVTYPE_WAIST = "Belt", INVTYPE_LEGS = "Legs", INVTYPE_FEET = "Boots",
  INVTYPE_WRIST = "Bracers", INVTYPE_HAND = "Gloves", INVTYPE_CLOAK = "Cloak", INVTYPE_WEAPON = "Weapon",
  INVTYPE_2HWEAPON = "Weapon", INVTYPE_SHIELD = "Shield", INVTYPE_FINGER = "Ring", INVTYPE_NECK = "Neck",
  INVTYPE_TRINKET = "Trinket", INVTYPE_WEAPONMAINHAND = "Weapon", INVTYPE_WEAPONOFFHAND = "Off-hand",
  INVTYPE_HOLDABLE = "Off-hand", INVTYPE_RANGED = "Ranged", INVTYPE_RANGEDRIGHT = "Ranged", INVTYPE_THROWN = "Ranged",
  INVTYPE_BAG = "Bag", INVTYPE_QUIVER = "Quiver", INVTYPE_BODY = "Shirt", INVTYPE_TABARD = "Tabard" }

local function plural(n) return n == 1 and "" or "s" end
local function inZone(zone) return zone and (" in " .. zone) or "" end

-- The profession's English name (the recipe data's), for the tables above.
local function englishName(key, profession)
  local prof = P.Prof(key, profession)
  local data = prof and prof.skillLine and ns.recipeData and ns.recipeData[prof.skillLine]
  return data and data.name or profession
end

----------------------------------------------------------------------
-- Materials and steps of a skill plan, as the plan window shows them
----------------------------------------------------------------------

-- One material: how many the plan needs, what one costs and where, so the window can show what
-- you have, what you're short, and what the shortfall costs.
local function matEntry(key, item, need, market, elsewhere)
  local entry = { item = item, name = P.ItemName(item), need = need }
  local unit, source = market.buy(item)
  if unit then
    entry.each = floor(unit * 100 + 0.5) / 100
    entry.where = source == "ah" and "auction house" or (market.vendors[item].name or "vendor")
    -- An estimated price, from a vendor you haven't opened.
    if source ~= "ah" and market.vendors[item].guess then entry.guess = true end
    -- Where to get it: that vendor, or the nearest auctioneer.
    if source == "ah" then
      entry.near = "auctioneer"
    else
      local npc = market.vendors[item].spot or P.Npc(market.vendors[item].npc)
      if npc.map and npc.x ~= nil then entry.map, entry.x, entry.y = npc.map, npc.x, npc.y end
    end
  end
  -- "(+12 on Ana Brightwood)": what your other characters could mail over.
  if elsewhere then entry.also = P.Elsewhere(key, item) end
  return entry
end

local function place(row)
  if row and row.map and row.x ~= nil then
    return { map = row.map, x = row.x, y = row.y, where = row.who }
  end
  return {}
end

local function put(step, spot)
  for k, v in pairs(spot) do step[k] = v end
  return step
end

local function withWho(spot, who)
  local out = copy(spot or {})
  out.who = who
  return out
end

-- The step for putting down a camp station (a Tanning Rack) before the crafts that need it.
local function stationStep(item)
  return { k = "station", item = item, icon = item, n = 1, title = "Place a " .. P.ItemName(item),
    sub = "Beside a campfire, then craft next to it. It's used up when placed" }
end

-- The step for a tool or station no price or recipe is known for.
local function getStep(item)
  return { k = "buy", item = item, icon = item, n = 1, title = "Get 1 " .. P.ItemName(item),
    sub = "This recipe needs it. No price is known, and you don't know how to make it" }
end

-- The step for training a rank: done once the profession's cap is past where it was.
local function rankStep(profession, rank)
  local at = rank.who and (rank.who .. inZone(rank.zone)) or (P.A(profession) .. " trainer")
  -- The fee is built in for most ranks. A trainer the built-in lists don't cover may not teach it.
  local fee = (rank.fee or 0) > 0 and (", " .. Money(rank.fee)) or ""
  local unsure = rank.who and rank.fee and not rank.sure and ". Whether this trainer teaches it isn't in the data yet" or ""
  local step = { k = "rank", profession = profession, cap = rank.cap, cost = (rank.fee or 0) > 0 and rank.fee or nil,
    teach = rank.spell, prof = rank.spell and profession or nil, at = rank.at,
    title = rank.cap == 0 and ("Learn %s"):format(profession) or ("Train %s %s"):format(rank.name, profession),
    sub = rank.cap == 0 and (rank.fee and ("At %s%s. You haven't learned it yet%s"):format(at, fee, unsure)
        or ("At %s. You haven't learned it yet; what it costs isn't counted"):format(at))
      or ("At %s%s. It raises the cap past %d%s"):format(at, fee, rank.cap, unsure) }
  return put(step, place(rank))
end

-- Turns a skill plan into the checklist the plan window shows: steps, materials and a summary.
local function delivery(plan, key, market)
  local owned = P.Owned(key)
  local ah = P.AuctionHouse(key)
  local steps = {}
  local function at(row) return (row.who or "a vendor") .. inZone(row.zone) end

  for _, u in ipairs(plan.used) do
    if u.mail > 0 and u.n > u.bags + u.bank then
      local take = min(u.mail, u.n - u.bags - u.bank)
      steps[#steps + 1] = { k = "collect", title = ("Take %d %s"):format(take, u.name), sub = "From your mailbox",
        icon = u.item, item = u.item, n = take, target = u.bags + u.bank + take, near = "mailbox" }
    end
  end

  local function buyStep(row, first)
    local step = { k = "buy", title = ("Buy %d %s"):format(row.n, row.name),
      sub = at(row) .. ", " .. (row.guess and "about " or "") .. Money(row.total) .. (row.guess and " (estimate)" or ""),
      icon = row.item, item = row.item, n = row.n }
    -- Known from what's recorded: done once you hold this many. Later stages can't be known
    -- ahead (materials get used up in between), so the window counts from when the step comes up.
    if first then step.target = ((owned[row.item] or {}).total or 0) + row.n end
    -- So a later purchase at the same vendor can be folded into this trip (G.FoldBuys).
    step.at, step.unit = at(row), row.n > 0 and row.total / row.n or 0
    return put(step, place(row))
  end

  -- Every vendor purchase goes up front, one step per item, so each vendor is one trip: also when
  -- the gold on hand doesn't cover the plan (the summary says how much is short).
  -- Auction house buys aren't steps: they're in the materials list, where the plan window turns
  -- them into one shopping list to buy all at once at the start. Vendor buys are trips to a place.
  for _, row in ipairs(plan.shopping) do
    if row.source ~= "ah" then steps[#steps + 1] = buyStep(row, true) end
  end

  local learnAt = {}
  for _, l in ipairs(plan.learns) do
    if not l.tool and not learnAt[l.spell] then learnAt[l.spell] = l end
  end
  local ranks, nextRank = list(plan.ranks), 1
  for index, st in ipairs(plan.stretches) do
    -- A rank is trained right before the first crafts that go past its cap.
    while ranks[nextRank] and st.to > ranks[nextRank].cap do
      steps[#steps + 1] = rankStep(plan.profession, ranks[nextRank])
      nextRank = nextRank + 1
    end
    local function learnStep(l, icon)
      local step = { k = "learn", title = "Learn " .. l.name, icon = icon, spell = l.spell,
        teach = l.how == "trainer" and l.spell or nil, prof = l.how == "trainer" and plan.profession or nil,
        -- A pattern bought from a vendor: the nearest seller from where you are, live (Plan.lua).
        pattern = l.how == "vendor" and l.item or nil,
        need = l.skill, -- the skill it's learned at (G.GroupStops)
        cost = (not l.unknownCost and (l.cost or 0) > 0) and l.cost or nil }
      if l.how == "ah" then
        step.sub = "Buy the pattern at the auction house (it's on your shopping list), about " .. Money(l.cost)
        put(step, place(withWho(ah, "Auction house")))
        step.near = "auctioneer"
      else
        if l.unknownCost then
          step.sub = "At " .. P.A(plan.profession) .. " trainer. What it costs isn't known until you open one"
        else
          step.sub = at(l) .. ", " .. Money(l.cost)
        end
        put(step, place(l))
      end
      return step
    end
    local l = learnAt[st.spell]
    learnAt[st.spell] = nil
    if l then steps[#steps + 1] = learnStep(l, st.item) end
    -- The recipe of a tool these crafts need, learned first.
    for _, pre in ipairs(st.pre or {}) do steps[#steps + 1] = learnStep(pre, pre.icon) end
    for _, m in ipairs(st.makes) do
      steps[#steps + 1] = { k = "make", title = ("Make %d %s"):format(m.n, m.name),
        sub = "From " .. table.concat(#m.from > 0 and m.from or { "what you have" }, ", "),
        icon = m.item, spell = m.spell, n = m.n }
    end
    for _, item in ipairs(st.missing or {}) do
      if item ~= st.station then steps[#steps + 1] = getStep(item) end
    end
    if st.station then steps[#steps + 1] = stationStep(st.station) end
    local about = st.low >= 1 and "" or "about "
    steps[#steps + 1] = { k = "craft", spell = st.spell, skill = st.to, profession = plan.profession,
      title = "Craft " .. st.name,
      sub = ("Until %s %d, %s%d craft%s"):format(plan.profession, st.to, about, st.crafts, plural(st.crafts)),
      icon = st.item, n = st.crafts,
      -- How many of what it makes are left to sell, disenchant or keep (G.SetMode adds that step).
      out = st.out, product = st.out and st.name or nil,
      -- For bad luck, worked out live in the window: how the recipe's chances go, and what one takes.
      diff = st.difficulty and copy(st.difficulty) or nil, reagents = st.reagents and copy(st.reagents) or nil }
  end

  local need = {}
  for _, u in ipairs(plan.used) do need[u.item] = (need[u.item] or 0) + u.n end
  for _, row in ipairs(plan.shopping) do need[row.item] = (need[row.item] or 0) + row.n end
  -- Patterns bought at the auction house go on the shopping list too.
  local patternNames = {}
  for _, l in ipairs(plan.learns) do
    if l.how == "ah" and l.item then
      need[l.item] = (need[l.item] or 0) + 1
      patternNames[l.item] = P.Item(l.item).name or ("Pattern: " .. l.name)
    end
  end
  local mats = {}
  for item, n in pairs(need) do
    local m = matEntry(key, item, n, market, true)
    if patternNames[item] then m.name = patternNames[item] end
    mats[#mats + 1] = m
  end
  table.sort(mats, function(a, b)
    if a.name ~= b.name then return a.name < b.name end
    return a.item < b.item
  end)

  local summary = ("Cost %s. You have %s."):format(Money(plan.cost.total), Money(plan.gold))
  if plan.short > 0 then
    summary = summary .. (" %s short."):format(Money(plan.short))
  end
  -- What the cheapest plan hides, and what to watch for.
  local notes = {}
  for _, t in ipairs(plan.tradeoffs) do
    notes[#notes + 1] = ("Making %s yourself saves %s but adds %d crafts."):format(t.name, Money(t.saves), t.crafts)
  end
  for _, w in ipairs(plan.warnings) do notes[#notes + 1] = w end
  return steps, mats, summary, notes
end
G.Delivery = delivery

----------------------------------------------------------------------
-- What becomes of what the leveling makes
----------------------------------------------------------------------

-- The window's three choices (P.CRAFTS) come down to two routes (P.RouteOf): "sell", the one
-- that costs least after a vendor has paid for what's made, for "vendor" and "disenchant"; and
-- "keep", the one that lays out the least gold. Within the "sell" route a choice only says what
-- happens to each batch: a "Sell N X" or "Disenchant N X" step right after it, and what that
-- brings back. So switching between vendor and disenchant swaps those steps in place, with
-- everything else and all progress left as it is (G.SetMode); switching to or from "keep" shows
-- the other route, which is worked out once per goal, behind the window (G.Compare).

-- How a level's steps are laid out. A plan kept at logout by a version that planned another way
-- (3: two routes, craft steps say what they leave, levels say their route) isn't put back.
G.LEVEL_FORMAT = 3

local SELL_NOTE = "Sell as your bags fill: what comes back goes toward the materials still to buy."

-- What a level's crafts bring back that way, in copper (0 for "keep").
local function backOf(entry, mode)
  local total = 0
  for _, step in ipairs(entry.steps or {}) do
    if step.k == "craft" and step.out and step.icon then
      local each = P.Worth(step.icon, mode)
      if each then total = total + step.out * each end
    end
  end
  return total
end

-- Makes a sell step (or the one already there) say what's done with that batch.
local function sellStep(step, craft, each, how, yields)
  local n, name = craft.out, craft.product or P.ItemName(craft.icon)
  step.k, step.item, step.icon, step.n = "sell", craft.icon, craft.icon, n
  step.how, step.back, step.yields = how, floor(n * each + 0.5), yields
  if how == "disenchant" then
    -- Disenchanted, and what that gives sold at the auction house.
    local gives = {}
    for _, y in ipairs(yields or {}) do gives[#gives + 1] = P.ItemName(y.item) end
    step.near, step.map, step.x, step.y, step.where = nil, nil, nil, nil, nil
    step.title = ("Disenchant %d %s"):format(n, name)
    step.sub = ("Sell the %s at the auction house: about %s (%s each, after its cut)"):format(
      #gives > 0 and table.concat(gives, ", ") or "materials", Money(n * each), Money(each))
  else
    step.near = "vendor"
    step.title = ("Sell %d %s"):format(n, name)
    step.sub = ("To any vendor, %s (%s each). Sell as your bags fill"):format(Money(n * each), Money(each))
  end
  return step
end

-- Turns one level's steps over to a choice: the sell step after each batch is rewritten, added
-- or taken out, and the level says what comes back. Levels with no choice to make (gathering
-- skills, plans put in by hand) have no mode and are left alone.
function G.SetMode(entry, mode)
  if type(entry) ~= "table" or type(entry.steps) ~= "table" or entry.mode == nil then return false end
  local steps, out, back = entry.steps, {}, 0
  for i, step in ipairs(steps) do
    if step.k ~= "sell" then
      out[#out + 1] = step
      if step.k == "craft" and step.out and step.icon then
        local each, how, yields = P.Worth(step.icon, mode)
        if each then
          -- The step that was there keeps what it knows (whether you've held the items).
          local old = steps[i + 1]
          old = old and old.k == "sell" and old.item == step.icon and old or {}
          out[#out + 1] = sellStep(old, step, each, how, yields)
          back = back + step.out * each
        end
      end
    end
  end
  for i = 1, max(#steps, #out) do steps[i] = out[i] end
  entry.mode = mode
  entry.back = mode ~= "keep" and back or nil
  entry.summary = entry.base or entry.summary
  if entry.back then
    entry.summary = entry.summary .. (" What you make brings back %s: %s after selling."):format(Money(entry.back),
      Money((entry.cost or 0) - entry.back))
  end
  return true
end

-- What a goal nets each of the ways its level's route serves, into compare: the gold laid out
-- less what comes back. total: the goal's whole cost with that level.
local function compareInto(compare, entry, total)
  for _, mode in ipairs(P.CRAFTS) do
    if P.RouteOf(mode) == entry.route then compare[mode] = floor(total - backOf(entry, mode) + 0.5) end
  end
  return compare
end

-- Brings a worked-out goal round to its level's choice: what comes back, the note about
-- selling, and the three figures to compare.
local function settle(t, entry)
  if type(t) ~= "table" or type(t.costs) ~= "table" or type(entry) ~= "table" or entry.mode == nil then return end
  local costs = t.costs
  costs.notes = type(costs.notes) == "table" and costs.notes or {}
  for i = #costs.notes, 1, -1 do
    if costs.notes[i] == SELL_NOTE then table.remove(costs.notes, i) end
  end
  costs.back = entry.back and floor(entry.back + 0.5) or nil
  if costs.back then table.insert(costs.notes, 1, SELL_NOTE) end
  t.mode = entry.mode
  if t.kind == "skill" then t.summary = entry.summary end
  t.compare = compareInto(type(t.compare) == "table" and t.compare or {}, entry, costs.total or 0)
end

----------------------------------------------------------------------
-- Where a recipe comes from
----------------------------------------------------------------------

local function costText(gold, others)
  local parts = {}
  if gold and gold > 0 then parts[#parts + 1] = Money(gold) end
  for _, o in ipairs(others or {}) do parts[#parts + 1] = tostring(o.n) .. " " .. tostring(o.name) end
  return table.concat(parts, ", ")
end

-- Everything a catalog needs to look sources up quickly: built once per catalog.
local function sourceContext(key, profession)
  local who = P.Info(key)
  local ctx = { key = key, profession = profession, trainers = P.TrainerOffers(key, profession),
    byScroll = {}, byName = {}, refs = ns.recipeSources or {} }
  local seq = 0
  for npc, v in P.Vendors() do
    local ok = type(v) == "table"
      and not (v.ruleset and who.ruleset and (v.ruleset ~= who.ruleset or v.faction ~= who.faction))
    if ok then
      for _, it in ipairs(list(v.items)) do
        seq = seq + 1
        local entry = { seq = seq, npc = npc, v = v, it = it }
        if it.id then
          ctx.byScroll[it.id] = ctx.byScroll[it.id] or {}
          table.insert(ctx.byScroll[it.id], entry)
        end
        -- "Pattern: Fine Leather Boots" teaches Fine Leather Boots.
        local taught = type(it.name) == "string" and it.name:match("^.-: (.+)$")
        if taught then
          ctx.byName[taught] = ctx.byName[taught] or {}
          table.insert(ctx.byName[taught], entry)
        end
      end
    end
  end
  return ctx
end

local function escape(text)
  return (tostring(text):gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"))
end

-- Where an unknown recipe comes from and what it costs. Returns a table:
--   how      "trainer" | "vendor" | "ah" | "drop" | "quest" | "auto" | "unknown"
--   gold     copper, when it costs gold
--   others   { { n, name, currency or item } } for costs that aren't gold
--   skill    profession skill needed to learn it, when known
--   reqs     other requirements, as the game words them ("Requires Friendly with this faction.")
--   npc, who, map, x, y, zone   when the place is known
--   confirmed  true when it comes from your own game or Forever's own data
--   label    short text for the dropdown ("5s", "30 Merchant's Favor", "drop")
--   lines    full sentences for the tooltip
local function recipeSource(ctx, spell, name, ref)
  ref = ref or {}
  local key, profession = ctx.key, ctx.profession
  local scroll = ref.p
  local ah = scroll and P.Price(scroll) or nil
  -- A pattern that binds when picked up (the game's own item data) can't be bought from anyone.
  local bound = scroll and ns.itemFacts and ns.itemFacts[scroll] and ns.itemFacts[scroll].o and true or false

  local function spot(src, npcId)
    local npc = P.Npc(npcId)
    src.npc, src.map, src.x, src.y, src.zone = npcId, npc.map, npc.x, npc.y, npc.subzone or npc.zone
  end
  -- For a trainer or vendor you haven't opened: the nearest of these NPCs whose place another
  -- addon knows (Questie's data, when it's installed). Says so in the tooltip.
  local function locate(src, ids, names)
    local here, best = P.Here(), nil
    for _, id in ipairs(ids) do
      for _, spot in ipairs(P.NpcPlaces(id) or {}) do
        if not best or P.Better(spot, 0, best, 0, here) then
          best = { map = spot.map, x = spot.x, y = spot.y, name = spot.name or names[id] }
        end
      end
    end
    if best then
      src.map, src.x, src.y = best.map, best.x, best.y
      src.who = src.who or best.name or "NPC"
      src.lines[#src.lines + 1] = ("Where %s stands comes from Questie's data."):format(tostring(best.name or src.who))
    end
    return src
  end
  local function done(src)
    if src.skill == nil then src.skill = ref.s end
    if ah and src.how ~= "ah" then
      src.ah = ah
      src.lines[#src.lines + 1] = ("The pattern is also on the auction house for %s."):format(Money(ah))
    end
    return src
  end

  -- 1. A trainer you've opened.
  local offer = ctx.trainers[name]
  if offer then
    local src = { how = "trainer", gold = offer.cost, skill = offer.skill > 0 and offer.skill or ref.s,
      who = offer.trainer, confirmed = true, label = Money(offer.cost) }
    spot(src, offer.npc)
    src.lines = { ("Taught by %s%s for %s."):format(tostring(offer.trainer), inZone(src.zone), Money(offer.cost)) }
    return done(src)
  end

  -- 2. A vendor you've opened, selling the pattern.
  local found, seen = {}, {}
  for _, entries in ipairs({ scroll and ctx.byScroll[scroll] or {}, name and ctx.byName[name] or {} }) do
    for _, entry in ipairs(entries) do
      if not seen[entry] then
        seen[entry] = true
        found[#found + 1] = entry
      end
    end
  end
  table.sort(found, function(a, b) return a.seq < b.seq end)
  local best, bestRank
  for _, entry in ipairs(found) do
    local it = entry.it
    local others = {}
    for _, o in ipairs(list(it.costs)) do
      others[#others + 1] = { n = o.n, name = o.name or "?", currency = o.currency, item = o.item }
    end
    local gold = it.price or 0
    local skill, reqs = nil, {}
    for _, line in ipairs(list(it.tip)) do
      local n = type(line) == "string" and line:match("^Requires " .. escape(profession) .. " %((%d+)%)$")
      if n then
        skill = tonumber(n)
      elseif type(line) == "string" and line:find("^Requires ") and line:find("faction", 1, true) then
        reqs[#reqs + 1] = line
      end
    end
    local label = costText(gold, others)
    local cand = { how = "vendor", gold = gold, others = others, skill = skill or ref.s, reqs = reqs,
      who = entry.v.name, confirmed = true, label = label ~= "" and label or "free", item = it.id, stock = it.stock }
    spot(cand, entry.npc)
    -- Prefer a gold price over other currencies, then the cheaper one.
    -- At the same price, the vendor you visited most recently.
    local rank, seenAt = (#others > 0 and 1 or 0) * 1e12 + gold, entry.v.savedAt or 0
    if not best or rank < bestRank or (rank == bestRank and seenAt > best.seenAt) then
      best, bestRank = cand, rank
      cand.seenAt = seenAt
    end
  end
  if best then
    best.lines = { ("Sold by %s%s for %s."):format(tostring(best.who), inZone(best.zone), best.label) }
    for _, o in ipairs(best.others) do
      if o.currency then
        best.lines[#best.lines + 1] = ("You have %d %s."):format(P.Currency(key, o.currency), o.name)
      end
    end
    for _, line in ipairs(best.reqs) do best.lines[#best.lines + 1] = line end
    return done(best)
  end

  local refs = ctx.refs
  local known = (refs.src and refs.src[spell]) or {}
  local names = refs.names or {}
  local function whoList(ids, count)
    local shown = {}
    for i = 1, min(3, #ids) do shown[i] = names[ids[i]] or ("NPC " .. tostring(ids[i])) end
    local more = (count or #ids) - #shown
    return table.concat(shown, ", ") .. (more > 0 and (" and %d more"):format(more) or "")
  end

  -- 3. A vendor in Forever's own data that you haven't opened yet.
  local costs = refs.costs and refs.costs[spell]
  if costs then
    local npcs = {}
    for npc, cost in pairs(costs) do
      local hasGold = false
      for _, c in ipairs(cost) do
        if c.g then hasGold = true end
      end
      npcs[#npcs + 1] = { hasGold and 0 or 1, npc, cost }
    end
    table.sort(npcs, function(a, b)
      if a[1] ~= b[1] then return a[1] < b[1] end
      return a[2] < b[2]
    end)
    local npc, cost = npcs[1][2], npcs[1][3]
    local gold, others = 0, {}
    for _, c in ipairs(cost) do gold = gold + (c.g or 0) end
    for _, c in ipairs(cost) do
      if c.c then
        local _, curName = P.Currency(key, c.c)
        others[#others + 1] = { n = c.n, name = curName or ("currency " .. c.c), currency = c.c }
      end
    end
    for _, c in ipairs(cost) do
      if c.i then others[#others + 1] = { n = c.n or 1, name = P.ItemName(c.i), item = c.i } end
    end
    local label = costText(gold, others)
    if label == "" then label = "?" end
    local vendor = names[npc] or "a vendor"
    return done(locate({ how = "vendor", gold = gold, others = others, who = vendor, confirmed = true, label = label,
      lines = { ("Sold by %s for %s."):format(vendor, label) } }, { npc }, names))
  end

  -- 4. Learned with the profession itself.
  if refs.auto and refs.auto[spell] then
    return done({ how = "auto", confirmed = true, label = "", lines = { "Learned with the profession." } })
  end

  -- 5. Forever's own sources, built in from Wowhead's Forever database: what a trainer charges
  -- for it, or that vendors sell its pattern (at the game's own price for the pattern).
  local wh = {}
  for _, w in ipairs(list(ref.w)) do wh[w] = true end
  if ref.tc or wh[6] then
    local src
    if ref.tc then
      src = { how = "trainer", gold = ref.tc, confirmed = true, label = Money(ref.tc),
        lines = { ("Taught by %s trainers for %s."):format(profession, Money(ref.tc)) } }
    else
      src = { how = "trainer", confirmed = false, label = "trainer",
        lines = { ("Taught by %s trainers. What it costs isn't in any data."):format(profession) } }
    end
    -- The trainers known to teach it (built in), else any of the profession's.
    local teachers = P.Teachers(key, spell)
    local any = #teachers == 0 and P.TrainersFor(key, profession, spell) or {}
    locate(src, #teachers > 0 and teachers or (#any > 0 and any) or known.t or {}, names)
    src.who = src.who or (P.A(profession) .. " trainer")
    return done(src)
  end
  local shelf = scroll and wh[5] and ns.itemFacts and ns.itemFacts[scroll] and ns.itemFacts[scroll].b or nil
  if shelf and shelf > 0 then
    local gold = floor(shelf + 0.5)
    local src = { how = "vendor", gold = gold, others = {}, confirmed = true, label = Money(gold), item = scroll }
    local shop = P.NearestSeller(key, scroll, true)
    if shop then
      src.who, src.map, src.x, src.y, src.zone = shop.name, shop.map, shop.x, shop.y, shop.zone
      src.lines = { ("Sold by %s%s for %s."):format(tostring(shop.name), inZone(shop.zone), Money(gold)),
        ("Where %s stands comes from Questie's data."):format(tostring(shop.name)) }
    else
      src.who = "a vendor"
      src.lines = { ("Sold by vendors for %s."):format(Money(gold)) }
      if known.v then locate(src, known.v, names) end
    end
    return done(src)
  end

  -- 6. Classic's data, which Forever may have changed.
  local note = " (Classic data, not confirmed for Forever)"
  if known.t then
    return done(locate({ how = "trainer", confirmed = false, label = "trainer",
      lines = { ("Taught by trainers such as %s%s. The cost isn't known until you open one.")
        :format(whoList(known.t, known.tn), note) } }, known.t, names))
  end
  if known.v then
    return done(locate({ how = "vendor", confirmed = false, label = "vendor",
      lines = { ("Sold by %s%s."):format(whoList(known.v, known.vn), note) } }, known.v, names))
  end
  if known.q then
    return done({ how = "quest", confirmed = false, label = "quest", lines = { "A quest reward" .. note .. "." } })
  end
  if known.d then
    if ah then
      return done({ how = "ah", gold = ah, confirmed = false, label = Money(ah) .. " at the AH", item = scroll,
        lines = { ("The pattern is on the auction house for %s."):format(Money(ah)),
          ("It drops from %s%s."):format(whoList(known.d, known.dn), note) } })
    end
    if bound then
      return done({ how = "drop", confirmed = false, label = "drop only", bound = true,
        lines = { ("Can't be bought: the pattern drops from %s%s and binds when picked up.")
          :format(whoList(known.d, known.dn), note) } })
    end
    return done({ how = "drop", confirmed = false, label = "drop",
      lines = { ("Drops from %s%s."):format(whoList(known.d, known.dn), note) } })
  end
  if ah then
    return done({ how = "ah", gold = ah, confirmed = false, label = Money(ah) .. " at the AH", item = scroll,
      lines = { ("The pattern is on the auction house for %s."):format(Money(ah)) } })
  end
  -- Forever's own recipes, which Classic's data doesn't have.
  if wh[4] then
    return done({ how = "quest", confirmed = true, label = "quest", lines = { "A quest reward." } })
  end
  if wh[2] then
    if bound then
      return done({ how = "drop", confirmed = true, label = "drop only", bound = true,
        lines = { "Can't be bought: the pattern only drops, and binds when picked up." } })
    end
    return done({ how = "drop", confirmed = true, label = "drop", lines = { "The pattern drops in the world." } })
  end
  return done({ how = "unknown", confirmed = false, label = "?",
    lines = { "Where this recipe comes from isn't in any data yet." } })
end

----------------------------------------------------------------------
-- Merchant's Favor: the cheapest way to earn a given amount
--
-- Favor comes from Waylaid Crates. You get an empty crate (looted, or from the auction house),
-- fill it with one of the materials it accepts, and hand it in. What you already own is used
-- first (crates and materials, free), then the cheapest crates and fills at auction house and
-- vendor prices, making materials from sub-materials where the character can.
--
-- What each crate takes and pays comes from a community guide and players' reports, not from
-- the game's own data, so it's flagged as unconfirmed wherever it's shown:
--   - fills: wow-professions.com's Merchant's Favor guide
--   - every crate pays a flat 5 Favor, with about a 15% chance of double (players' reports)
--   - Artisan crates (level 35) are left out: their fills aren't recorded here
----------------------------------------------------------------------

local FAVOR = 3402
local PER_CRATE = 5
G.FAVOR = FAVOR

-- { crate item, name, character level needed, { { material item, name, count }, ... } }
local CRATES = {
  { 248684, "Waylaid Crate: Apprentice Textiles", 10, { { 2589, "Linen Cloth", 40 }, { 2318, "Light Leather", 20 } } },
  { 248683, "Waylaid Crate: Apprentice Ore", 10, { { 2770, "Copper Ore", 20 }, { 2771, "Tin Ore", 20 } } },
  { 248682, "Waylaid Crate: Apprentice Herbs", 10, { { 2447, "Peacebloom", 20 }, { 765, "Silverleaf", 20 },
    { 2449, "Earthroot", 10 }, { 785, "Mageroyal", 10 }, { 2450, "Briarthorn", 10 } } },
  { 248685, "Waylaid Crate: Apprentice Curiosities", 10, { { 10940, "Strange Dust", 20 },
    { 10939, "Greater Magic Essence", 4 }, { 10978, "Small Glimmering Shard", 6 }, { 11084, "Large Glimmering Shard", 2 } } },
  { 248702, "Waylaid Crate: Apprentice Fabrics", 10, { { 4231, "Cured Light Hide", 2 }, { 2996, "Bolt of Linen Cloth", 20 } } },
  { 248703, "Waylaid Crate: Apprentice Ingots", 10, { { 2840, "Copper Bar", 20 }, { 3576, "Tin Bar", 20 },
    { 2841, "Bronze Bar", 10 } } },
  { 248704, "Waylaid Crate: Apprentice Parts", 10, { { 4359, "Handful of Copper Bolts", 16 }, { 4361, "Copper Tube", 16 },
    { 4363, "Copper Modulator", 4 } } },
  { 248688, "Waylaid Crate: Journeyman Textiles", 10, { { 2592, "Wool Cloth", 40 }, { 4306, "Silk Cloth", 40 },
    { 2319, "Medium Leather", 20 } } },
  { 248687, "Waylaid Crate: Journeyman Ore", 10, { { 2775, "Silver Ore", 10 }, { 2772, "Iron Ore", 20 } } },
  { 248686, "Waylaid Crate: Journeyman Herbs", 10, { { 3820, "Stranglekelp", 10 }, { 2453, "Bruiseweed", 10 },
    { 3355, "Wild Steelbloom", 10 }, { 3369, "Grave Moss", 10 }, { 3356, "Kingsblood", 10 } } },
  { 248689, "Waylaid Crate: Journeyman Curiosities", 10, { { 11083, "Soul Dust", 20 },
    { 11082, "Greater Astral Essence", 4 }, { 11138, "Small Glowing Shard", 6 }, { 11139, "Large Glowing Shard", 2 } } },
  { 248705, "Waylaid Crate: Journeyman Fabrics", 10, { { 2997, "Bolt of Woolen Cloth", 6 },
    { 4305, "Bolt of Silk Cloth", 10 }, { 4233, "Cured Medium Hide", 2 } } },
  { 248706, "Waylaid Crate: Journeyman Ingots", 10, { { 2842, "Silver Bar", 10 }, { 3575, "Iron Bar", 20 } } },
  { 248707, "Waylaid Crate: Journeyman Parts", 10, { { 4371, "Bronze Tube", 8 }, { 4375, "Whirring Bronze Gizmo", 7 },
    { 4382, "Bronze Framework", 4 }, { 10558, "Gold Power Core", 45 } } },
  { 248693, "Waylaid Crate: Expert Textiles", 20, { { 4338, "Mageweave Cloth", 40 }, { 4234, "Heavy Leather", 20 } } },
  { 248692, "Waylaid Crate: Expert Ore", 20, { { 2776, "Gold Ore", 10 }, { 3858, "Mithril Ore", 20 } } },
  { 248690, "Waylaid Crate: Earthly Expert Herbs", 20, { { 3357, "Liferoot", 20 }, { 3818, "Fadeleaf", 10 },
    { 3821, "Goldthorn", 10 }, { 3358, "Khadgar's Whisker", 10 } } },
  { 248691, "Waylaid Crate: Flowering Expert Herbs", 20, { { 3819, "Wintersbite", 10 }, { 4625, "Firebloom", 10 },
    { 8831, "Purple Lotus", 20 }, { 8836, "Arthas' Tears", 10 } } },
  { 248694, "Waylaid Crate: Expert Curiosities", 20, { { 11137, "Vision Dust", 20 },
    { 11135, "Greater Mystic Essence", 4 }, { 11177, "Small Radiant Shard", 6 }, { 11178, "Large Radiant Shard", 2 } } },
  { 248708, "Waylaid Crate: Expert Fabrics", 20, { { 4339, "Bolt of Mageweave", 8 }, { 4236, "Cured Heavy Hide", 2 } } },
  { 248709, "Waylaid Crate: Expert Ingots", 20, { { 3860, "Mithril Bar", 20 }, { 3859, "Steel Bar", 15 },
    { 3577, "Gold Bar", 10 } } },
  { 248710, "Waylaid Crate: Expert Parts", 20, { { 4387, "Iron Strut", 8 }, { 10559, "Mithril Tube", 5 },
    { 10560, "Unstable Trigger", 12 }, { 10561, "Mithril Casing", 5 } } },
}
G.CRATES = CRATES

local FAVOR_NOTE = "What each crate takes and pays (5 Favor each, sometimes double) comes from a guide and "
  .. "players' reports, not the game's data. Check the crate's tooltip before filling it."

local CRATE_NAMES = {}
for _, crate in ipairs(CRATES) do
  CRATE_NAMES[crate[1]] = crate[2]
  for _, fill in ipairs(crate[4]) do CRATE_NAMES[fill[1]] = fill[2] end
end

local function nameOf(item)
  return P.Item(item).name or CRATE_NAMES[item] or P.LiveName(item) or ("item " .. tostring(item))
end

-- A buying-and-making simulation for this character: the given materials, the market, and the
-- recipes it knows in every profession (for making fills from sub-materials).
local function favorSimulation(key, inventory, market, cache)
  local recipes = cache and cache.favorRecipes
  if not recipes then
    recipes = {}
    local c = P.Char(key)
    local profs = {}
    for prof in pairs(list(c and c.professions and c.professions.list)) do profs[#profs + 1] = prof end
    table.sort(profs)
    for _, prof in ipairs(profs) do
      for _, r in ipairs(P.BuildRecipes(key, prof, false, market) or {}) do
        if r.known then recipes[#recipes + 1] = r end
      end
    end
    if cache then cache.favorRecipes = recipes end
  end
  local sim = P.NewRun(recipes, market, inventory, 0)
  sim.whole = true
  return sim
end

-- What a run of buying and making comes to, from the simulation's operations: what to buy
-- (with where), what's used of what you own, what to make, and the gold.
local function opRows(sim, allOps, market, warnings)
  local buys, uses, makes, makeOrder = {}, {}, {}, {}
  for _, op in ipairs(allOps) do
    if op[1] == "buy" then
      local k = op[2] .. ":" .. op[4]
      buys[k] = buys[k] or { item = op[2], name = nameOf(op[2]), source = op[4], n = 0, unit = op[5] }
      buys[k].n = buys[k].n + op[3]
    elseif op[1] == "use" then
      uses[op[2]] = (uses[op[2]] or 0) + op[3]
    elseif op[1] == "make" then
      if not makes[op[2]] then makeOrder[#makeOrder + 1] = op[2] end
      makes[op[2]] = (makes[op[2]] or 0) + op[3]
    end
  end
  local bySpell = {}
  for _, r in ipairs(sim.recipes) do bySpell[r.spell] = r end
  local buyRows, gold = {}, 0
  for _, e in pairs(buys) do
    local row = copy(e)
    row.n = whole(e.n)
    row.total = row.n * e.unit
    buyRows[#buyRows + 1] = row
    gold = gold + row.total
  end
  table.sort(buyRows, function(a, b)
    if a.source ~= b.source then return a.source < b.source end
    if a.name ~= b.name then return a.name < b.name end
    return a.item < b.item
  end)
  for _, row in ipairs(buyRows) do
    if row.source == "vendor" then
      local v = market.vendors[row.item]
      local npc = v.spot or (v.npc and P.Npc(v.npc)) or {}
      row.who, row.map, row.x, row.y, row.zone = v.name, npc.map, npc.x, npc.y, npc.subzone or npc.zone
      row.guess = v.guess
    else
      local listed = P.Listed(row.item)
      if listed ~= nil and listed < row.n then
        warnings[#warnings + 1] = ("Only %d %s were listed when last scanned, and this needs %d.")
          :format(listed, row.name, row.n)
      end
    end
  end
  local useRows = {}
  for item, n in pairs(uses) do useRows[#useRows + 1] = { item = item, name = nameOf(item), n = whole(n) } end
  table.sort(useRows, function(a, b) return a.item < b.item end)
  local makeRows = {}
  for _, spell in ipairs(makeOrder) do
    local r = bySpell[spell]
    local from = {}
    for _, reagent in ipairs(r.reagents) do from[#from + 1] = nameOf(reagent[1]) end
    makeRows[#makeRows + 1] = { spell = spell, name = r.name, item = r.item, n = whole(makes[spell]), from = from }
  end
  return buyRows, useRows, makeRows, gold
end

-- The cheapest crates to reach `need` Merchant's Favor in total. Returns:
--   need, have, crateCount, short (Favor still missing when crates run out)
--   crates   { { item, name, n, fill = { item, name, n (per crate) } } }
--   buys     { { item, name, source, n, unit, total, who, map, x, y, zone } }
--   uses     { { item, name, n } }      owned crates and materials used
--   makes    { { spell, name, item, n, from } }
--   gold, warnings, inventory (what's left afterwards)
--   costs    what each crate came to, in the order they were picked (cheapest first)
-- `bought` (crate item -> how many) are crates something else already buys at the auction house,
-- so no more are counted on than were listed.
function G.PlanFavor(key, need, inventory, market, cache, bought)
  local level = P.Info(key).level or 0
  local have = P.Currency(key, FAVOR)
  local sim = favorSimulation(key, inventory, market, cache)
  local left = max(0, need - have)
  local wanted = math.ceil(left / PER_CRATE)
  local inv = copy(sim.inv)
  local boughtCrates, picked, allOps, warnings = copy(bought or {}), {}, {}, {}
  for _ = 1, wanted do
    local best
    for _, crate in ipairs(CRATES) do
      local item, name, minLevel, fills = crate[1], crate[2], crate[3], crate[4]
      -- A crate bought at the auction house can't be bought more often than it's listed.
      local listed = P.Listed(item)
      local skip = minLevel > level
        or ((inv[item] or 0) < 1 and listed ~= nil and (boughtCrates[item] or 0) >= listed)
      if not skip then
        local trial, ops = copy(inv), {}
        local g = sim:acquire(item, 1, trial, ops)
        if g then
          for _, fill in ipairs(fills) do
            local t2, o2 = copy(trial), {}
            local g2 = sim:acquire(fill[1], fill[3], t2, o2)
            if g2 then
              local total = g + g2
              if not best or total < best.total - 1e-9 then
                local all = {}
                for _, op in ipairs(ops) do all[#all + 1] = op end
                for _, op in ipairs(o2) do all[#all + 1] = op end
                best = { total = total, inv = t2, ops = all, item = item, name = name, fill = fill }
              end
            end
          end
        end
      end
      P.Yield()
    end
    if not best then break end
    inv = best.inv
    for _, op in ipairs(best.ops) do
      if op[1] == "buy" and op[2] == best.item then boughtCrates[best.item] = (boughtCrates[best.item] or 0) + 1 end
      allOps[#allOps + 1] = op
    end
    picked[#picked + 1] = best
  end
  sim.inv = inv

  local crates, crateBy = {}, {}
  for _, pick in ipairs(picked) do
    local k = pick.item .. ":" .. pick.fill[1]
    local e = crateBy[k]
    if not e then
      e = { item = pick.item, name = pick.name, n = 0, seq = #crates,
        fill = { item = pick.fill[1], name = nameOf(pick.fill[1]), n = pick.fill[3] } }
      crateBy[k] = e
      crates[#crates + 1] = e
    end
    e.n = e.n + 1
  end
  table.sort(crates, function(a, b)
    if a.name ~= b.name then return a.name < b.name end
    return a.seq < b.seq
  end)
  local buyRows, useRows, makeRows, gold = opRows(sim, allOps, market, warnings)
  -- Crates you own that the plan leaves alone, and what filling one would cost: so it's clear
  -- they were looked at.
  local usedItems = {}
  for _, pick in ipairs(picked) do usedItems[pick.item] = true end
  for _, crate in ipairs(CRATES) do
    local item, name, minLevel, fills = crate[1], crate[2], crate[3], crate[4]
    if (sim.inv[item] or 0) >= 1 and not usedItems[item] and wanted > 0 then
      local cheapest
      for _, fill in ipairs(fills) do
        local g = sim:acquire(fill[1], fill[3], copy(sim.inv), {})
        if g and (not cheapest or g < cheapest[1]) then cheapest = { g, fill[2], fill[3] } end
      end
      if minLevel > level then
        warnings[#warnings + 1] = ("Your %s isn't used: it needs level %d."):format(name, minLevel)
      elseif cheapest then
        warnings[#warnings + 1] = ("Your %s isn't used: filling it (%d %s, about %s) costs more than a whole "
          .. "cheaper crate."):format(name, cheapest[3], cheapest[2], Money(cheapest[1]))
      else
        warnings[#warnings + 1] = ("Your %s isn't used: nothing that fills it has a price."):format(name)
      end
    end
  end
  local each = {}
  for i, pick in ipairs(picked) do each[i] = pick.total end
  return { need = need, have = have, crateCount = #picked, short = max(0, left - #picked * PER_CRATE),
    crates = crates, buys = buyRows, uses = useRows, makes = makeRows, gold = gold, warnings = warnings,
    inventory = inv, note = FAVOR_NOTE, costs = each }
end

-- The vendor trips and the crafts of a Favor or reputation plan, as steps. (Auction house buys
-- aren't steps: they're in the materials list.)
local function tripSteps(plan, key, first)
  local owned = P.Owned(key)
  local steps = {}
  for _, row in ipairs(plan.buys) do
    if row.source ~= "ah" then
      local step = { k = "buy", item = row.item, icon = row.item, n = row.n,
        title = ("Buy %d %s"):format(row.n, row.name),
        sub = (row.who or "a vendor") .. inZone(row.zone) .. ", " .. (row.guess and "about " or "") .. Money(row.total)
          .. (row.guess and " (estimate)" or "") }
      if first then step.target = ((owned[row.item] or {}).total or 0) + row.n end
      step.at, step.unit = (row.who or "a vendor") .. inZone(row.zone), row.n > 0 and row.total / row.n or 0
      steps[#steps + 1] = put(step, place(row))
    end
  end
  for _, m in ipairs(plan.makes) do
    steps[#steps + 1] = { k = "make", spell = m.spell, n = m.n, icon = m.item,
      title = ("Make %d %s"):format(m.n, m.name), sub = "From " .. table.concat(m.from, ", ") }
  end
  return steps
end

local function favorSteps(plan, key, first)
  local steps = tripSteps(plan, key, first)
  -- One step for each kind of crate and what it's filled with, then the trip to hand them in
  -- (where you last earned Favor from an NPC, recorded when it happens).
  for _, e in ipairs(plan.crates) do
    local short = (e.name:gsub("Waylaid Crate: ", ""))
    steps[#steps + 1] = { k = "fill", item = e.fill.item, icon = e.item, n = e.n * e.fill.n, cur = FAVOR, favor = plan.need,
      crate = e.item, crates = e.n,
      title = ("Fill %d %s crate%s"):format(e.n, short, plural(e.n)),
      sub = ("With %d %s each%s"):format(e.fill.n, e.fill.name, e.n > 1 and (" (%d in all)"):format(e.n * e.fill.n) or "") }
  end
  if #plan.crates > 0 then
    steps[#steps + 1] = { k = "currency", cur = FAVOR, n = plan.need, icon = plan.crates[1].item, near = "crates",
      title = ("Hand in %d crate%s"):format(plan.crateCount, plural(plan.crateCount)),
      sub = ("Until you have %d Merchant's Favor (5 a crate, sometimes double)"):format(plan.need) }
  end
  return steps
end

----------------------------------------------------------------------
-- Reputation a pattern's vendor asks for: the cheapest Craftsman's Writs to earn it
----------------------------------------------------------------------

-- Reputation, in all, where each standing starts.
local STANDING_START = { Friendly = 3000, Honored = 9000, Revered = 21000, Exalted = 42000 }
-- The faction that Merchant's Favor vendors belong to, by side.
local COMMERCE = { Horde = "Durotar Supply and Logistics", Alliance = "Azeroth Commerce Authority" }
local REP_NOTE = "Craftsman's Writs: each order is said to count once a day (players' reports, not the game's "
  .. "data), and a writ may ask for more than one of its item. Read the writ before buying for it."

-- Forged Delivery Receipts: the other way to commerce reputation (the user, 2026-12-06: "another way to
-- earn the merchants favor reputation other than writs ... something to do with shady crates"). The
-- Uncertified Scribe at each side's trade hub (beside whoever takes crates) sells one for Merchant's
-- Favor once you're Friendly; used on an empty Waylaid Crate it makes a Notarized Shipping Container,
-- handed in where crates are for reputation, as often as you like. The items and the +50 are the game's
-- own data (the receipt's spell: "Slap a forged delivery receipt onto an empty Waylaid Crate ... for
-- +50 reputation"); the 15 Favor, Friendly, "any crate" and "no daily limit" are guides' (a vendor
-- you've opened that sells it gives the real price).
local RECEIPT = { item = 262902, container = 262917, favor = 15, rep = 50, from = "Friendly" }
G.RECEIPT = RECEIPT
local RECEIPT_NOTE = "Forged Delivery Receipts: sold by the Uncertified Scribe where crates are handed in, once "
  .. "you're Friendly; one on any empty Waylaid Crate makes a container worth 50 reputation, with no daily limit. "
  .. "The price and the limit come from guides, not the game's data. Put them on empty crates, not ones you've filled."

-- What a receipt costs in Merchant's Favor: what a vendor you've opened asks, else the guides' 15.
local function receiptFavor()
  for _, v in pairs(list(ns.db and ns.db.account and ns.db.account.vendors)) do
    for _, it in ipairs(list(type(v) == "table" and v.items)) do
      if type(it) == "table" and it.id == RECEIPT.item then
        for _, c in ipairs(list(it.costs)) do
          if c.currency == FAVOR and (c.n or 0) > 0 then return c.n, true end
        end
      end
    end
  end
  return RECEIPT.favor, false
end

-- The faction and standing a pattern's vendor asks for, or nil. ("Requires Honored with this
-- faction." on a Merchant's Favor vendor means the side's commerce faction.)
local function repNeeded(key, src)
  local favor = false
  for _, o in ipairs(list(src.others)) do
    if o.currency == FAVOR then favor = true end
  end
  for _, line in ipairs(list(src.reqs)) do
    local faction
    local standing = line:match("^Requires (%a+) with this faction")
    if standing then
      faction = favor and COMMERCE[P.Info(key).faction or ""] or nil
    else
      faction, standing = line:match("^Requires (.+) %- (%a+)$")
    end
    if faction and STANDING_START[standing] then return faction, standing end
  end
end

-- The higher of two standings (either may be nil).
local function higher(a, b)
  if not a or not b then return a or b end
  return STANDING_START[a] >= STANDING_START[b] and a or b
end

-- The cheapest way to a standing with a faction, a piece of reputation at a time: a Craftsman's
-- Writ (the writ owned or bought; the item it asks for owned, bought or made; each order once), or,
-- from Friendly, a Forged Delivery Receipt on an empty crate (the cheapest crate, and the Favor the
-- receipt costs: what you hold beyond `favorWanted`, else what earning it costs), whichever is the
-- least gold for its reputation. Returns:
--   faction, standing, need (reputation where the standing starts), have (nil when it isn't
--   recorded), left, short (still missing after all of it)
--   writs    { { quest, writ, title, items, rep, npc, upTo (reputation after it), map, x, y, who } }
--   receipts (how many), receiptFavor (each), favor (Merchant's Favor they cost in all), receiptRep
--   (each), receiptUpTo (reputation after them), receiptGold (the crates), favorGold (about what
--   earning their Favor costs)
--   buys, uses, makes, gold, warnings, inventory   as G.PlanFavor
function G.PlanRep(key, faction, standing, inventory, market, cache, favorWanted)
  local need = STANDING_START[standing]
  local have = P.Reputation(key, faction)
  local out = { faction = faction, standing = standing, need = need, have = have, left = 0, short = 0, writs = {},
    receipts = 0, favor = 0, buys = {}, uses = {}, makes = {}, gold = 0, warnings = {}, inventory = inventory, note = REP_NOTE }
  if have == nil then return out end
  local left = max(0, need - have)
  out.left, out.short = left, left
  local all = left > 0 and P.Writs(key) or nil
  if not all then return out end
  local sim = favorSimulation(key, inventory, market, cache)
  local start = copy(sim.inv)
  -- Only writs you hold or that have a price can be delivered.
  local writs = {}
  for _, w in ipairs(all) do
    if (w.rep or 0) > 0 and ((start[w.writ] or 0) >= 1 or market.buy(w.writ)) then writs[#writs + 1] = w end
  end

  -- What a receipt's Favor costs. Favor you hold beyond what the patterns take pays for the first
  -- ones; past that it's earned with crates, each dearer than the last: the crates the k-th receipt
  -- adds to the ones before, from the cheapest crates there are (worked out once, for as many
  -- receipts as the whole gap would take). nil when there are no more crates to earn it with.
  favorWanted = favorWanted or 0
  local each = receiptFavor()
  local held = P.Currency(key, FAVOR)
  local curve
  local function cratesFor(n)
    return math.ceil(max(0, favorWanted + n * each - held) / PER_CRATE)
  end
  local function favorCost(k)
    local from, to = cratesFor(k - 1), cratesFor(k)
    if to == 0 then return 0 end
    if not curve then
      local most = math.ceil(left / RECEIPT.rep)
      curve = G.PlanFavor(key, favorWanted + most * each, copy(start), market, cache).costs
    end
    if to > #curve then return nil end
    local g = 0
    for i = from + 1, to do g = g + curve[i] end
    return g
  end

  -- One pass: a piece of reputation at a time, whichever costs least for what it gives, with no
  -- more than `cap` receipts.
  local function attempt(cap)
    local inv = copy(start)
    local boughtCrates, picked, allOps, used = {}, {}, {}, {}
    local gained, receipts, crateGold, favorGold = 0, 0, 0, 0
    -- The cheapest empty crate to put a receipt on: one you hold, else the cheapest listed.
    local function emptyCrate()
      local best
      for _, crate in ipairs(CRATES) do
        local item = crate[1]
        local listed = P.Listed(item)
        if (inv[item] or 0) >= 1 or listed == nil or (boughtCrates[item] or 0) < listed then
          local trial, ops = copy(inv), {}
          local g = sim:acquire(item, 1, trial, ops)
          if g and (not best or g < best.gold - 1e-9) then best = { gold = g, inv = trial, ops = ops, item = item } end
        end
      end
      return best
    end
    -- The best writ's gold per reputation the last time they were all looked at. Writs only get
    -- dearer as materials are used up, so a receipt that beats it needs no second look at them.
    local writFloor
    while gained < left do
      local receipt
      if receipts < cap and have + gained >= STANDING_START[RECEIPT.from] then
        local fg = favorCost(receipts + 1)
        local crate = fg and emptyCrate()
        if crate then receipt = { per = (crate.gold + fg) / RECEIPT.rep, crate = crate, favorGold = fg } end
      end
      local best
      if not (receipt and writFloor and receipt.per <= writFloor) then
        for _, w in ipairs(writs) do
          if not used[w.quest] then
            local trial, ops = copy(inv), {}
            local g = sim:acquire(w.writ, 1, trial, ops)
            for _, it in ipairs(w.items) do
              local more = g and sim:acquire(it[1], it[2], trial, ops)
              g = more and (g + more) or nil
            end
            if g and (not best or g / w.rep < best.per - 1e-9) then
              best = { per = g / w.rep, inv = trial, ops = ops, writ = w }
            end
          end
          P.Yield()
        end
        writFloor = best and best.per or math.huge
      end
      if receipt and (not best or receipt.per < best.per - 1e-9) then
        inv = receipt.crate.inv
        for _, op in ipairs(receipt.crate.ops) do
          if op[1] == "buy" and op[2] == receipt.crate.item then
            boughtCrates[receipt.crate.item] = (boughtCrates[receipt.crate.item] or 0) + 1
          end
          allOps[#allOps + 1] = op
        end
        receipts, gained = receipts + 1, gained + RECEIPT.rep
        crateGold, favorGold = crateGold + receipt.crate.gold, favorGold + receipt.favorGold
        P.Yield()
      elseif best then
        inv = best.inv
        used[best.writ.quest] = true
        for _, op in ipairs(best.ops) do allOps[#allOps + 1] = op end
        gained = gained + best.writ.rep
        picked[#picked + 1] = best.writ
      else
        break
      end
    end
    return { inv = inv, bought = boughtCrates, picked = picked, ops = allOps, gained = gained,
      receipts = receipts, crateGold = crateGold, favorGold = favorGold }
  end

  -- The receipts' Favor has to be earned for real, beside the patterns' and after the empty crates
  -- the receipts themselves take. When the crates don't stretch that far, fewer receipts.
  local got, earn
  local cap = math.huge
  for try = 1, 6 do
    got, earn = attempt(cap), nil
    local favor = favorWanted + got.receipts * each
    if got.receipts == 0 or favor <= held then break end
    earn = G.PlanFavor(key, favor, copy(got.inv), market, cache, got.bought)
    if earn.short <= 0 then break end
    cap = try < 5 and max(0, got.receipts - math.ceil(earn.short / each)) or 0
  end

  local picked, at = {}, have
  for _, writ in ipairs(got.picked) do
    local w = copy(writ)
    -- Where it's handed in: the nearest place the other addon has for who takes it.
    local here, spot = P.Here(), nil
    for _, place in ipairs(w.npc and P.NpcPlaces(w.npc) or {}) do
      if not spot or P.Better(place, 0, spot, 0, here) then spot = place end
    end
    if spot then w.map, w.x, w.y, w.who = spot.map, spot.x, spot.y, spot.name end
    -- The writs are delivered first (they may be what gets you to Friendly), then the receipts.
    at = at + w.rep
    w.upTo = min(need, at)
    picked[#picked + 1] = w
  end
  sim.inv = got.inv
  out.writs, out.short, out.inventory = picked, max(0, left - got.gained), got.inv
  out.buys, out.uses, out.makes, out.gold = opRows(sim, got.ops, market, out.warnings)
  if got.receipts > 0 then
    out.receipts, out.receiptFavor, out.favor, out.receiptRep = got.receipts, each, got.receipts * each, RECEIPT.rep
    out.receiptUpTo, out.receiptGold, out.favorGold = min(need, have + got.gained), got.crateGold, got.favorGold
    -- The Favor plan for the patterns' and the receipts' Favor together, from what's left here.
    out.earn = earn
    out.note = out.note .. " " .. RECEIPT_NOTE
  end
  return out
end

-- The reputation plan as steps: the trips and crafts, one delivery for each writ, and when the
-- writs don't get all the way, a step for the rest.
local function repSteps(rep, key, first)
  local steps = tripSteps(rep, key, first)
  for _, w in ipairs(rep.writs) do
    local wants = {}
    for _, it in ipairs(w.items) do wants[#wants + 1] = it[2] .. " " .. nameOf(it[1]) end
    steps[#steps + 1] = put({ k = "writ", quest = w.quest, icon = w.writ, faction = rep.faction, n = w.upTo,
      title = "Deliver " .. table.concat(wants, ", "),
      sub = ("%s, +%d reputation"):format(w.title, w.rep) }, place(w))
  end
  if (rep.receipts or 0) == 0 then
    for _, st in ipairs(G.RepRest(rep)) do steps[#steps + 1] = st end
  end
  return steps
end

-- The step for reputation the plan doesn't get: nothing when it gets all of it.
function G.RepRest(rep)
  local sub
  if rep.have == nil then
    sub = "Your standing with them isn't recorded yet"
  elseif rep.short > 0 then
    local some = #rep.writs > 0 or (rep.receipts or 0) > 0
    if (rep.receipts or 0) == 0 and rep.have + (rep.left - rep.short) < STANDING_START[RECEIPT.from] then
      sub = (#rep.writs > 0 and "%d more reputation after these writs. More orders count tomorrow"
        or "%d more reputation, from Craftsman's Writs. None you hold or with an auction price was found")
    elseif some then
      sub = "%d more reputation after these. More writ orders count tomorrow, and receipts on empty crates count any time"
    else
      sub = "%d more reputation, from Craftsman's Writs or receipts on empty crates. Nothing for either has a price"
    end
    sub = sub:format(rep.short)
  else
    return {}
  end
  return { { k = "rep", faction = rep.faction, n = rep.need,
    title = ("Reach %s with %s"):format(rep.standing, rep.faction), sub = sub } }
end

-- What comes after the Favor is earned: the receipts (bought with it, put on empty crates, handed
-- in where crates are), and when all of it doesn't get the whole way, a step for the rest.
local function repTail(rep)
  local steps = {}
  local n = rep.receipts or 0
  if n == 0 then return steps end
  -- (Either is also done once the reputation is there: you may buy and hand in a few at a time.)
  steps[#steps + 1] = { k = "collect", item = RECEIPT.item, icon = RECEIPT.item, n = n, near = "crates",
    faction = rep.faction, rep = rep.receiptUpTo,
    title = ("Buy %d Forged Delivery Receipt%s"):format(n, plural(n)),
    sub = ("From the Uncertified Scribe where crates are handed in, %d Merchant's Favor each%s"):format(
      rep.receiptFavor, n > 1 and (" (%d in all)"):format(rep.favor) or "") }
  steps[#steps + 1] = { k = "writ", icon = RECEIPT.container, faction = rep.faction, n = rep.receiptUpTo, near = "crates",
    title = n > 1 and ("Put a receipt on %d empty crates and hand them in"):format(n)
      or "Put the receipt on an empty crate and hand it in",
    sub = n > 1 and ("Each becomes a Notarized Shipping Container, +%d reputation (%d in all)"):format(rep.receiptRep, n * rep.receiptRep)
      or ("It becomes a Notarized Shipping Container, +%d reputation"):format(rep.receiptRep) }
  for _, st in ipairs(G.RepRest(rep)) do steps[#steps + 1] = st end
  return steps
end

-- What a reputation plan's gold went on, for the cost's breakdown; nil when it cost nothing.
local function repPart(rep)
  local parts = {}
  if #rep.writs > 0 then parts[#parts + 1] = ("%d writ%s"):format(#rep.writs, plural(#rep.writs)) end
  if (rep.receipts or 0) > 0 then
    parts[#parts + 1] = ("%d empty crate%s for receipts"):format(rep.receipts, plural(rep.receipts))
  end
  if #parts == 0 then return nil end
  return { ("%s toward %s with %s"):format(table.concat(parts, " and "), rep.standing, rep.faction), floor(rep.gold + 0.5) }
end

-- What a reputation plan adds to a goal's summary line and its notes.
local function repWords(rep)
  local words
  if rep.have == nil then
    words = (" Also needs %s with %s."):format(rep.standing, rep.faction)
  elseif #rep.writs > 0 or (rep.receipts or 0) > 0 then
    local parts = {}
    if #rep.writs > 0 then parts[#parts + 1] = ("%d writ%s"):format(#rep.writs, plural(#rep.writs)) end
    if (rep.receipts or 0) > 0 then
      parts[#parts + 1] = ("%d receipt%s on empty crates (%d Merchant's Favor)"):format(rep.receipts, plural(rep.receipts), rep.favor)
    end
    words = (" That includes about %s for %s toward %s with %s (%d reputation to go)."):format(
      Money(rep.gold), table.concat(parts, " and "), rep.standing, rep.faction, rep.left)
  else
    words = (" Also needs %s with %s (%d reputation to go)."):format(rep.standing, rep.faction, rep.left)
  end
  local notes = {}
  if rep.have ~= nil and rep.short > 0 then
    notes[#notes + 1] = ((rep.receipts or 0) > 0 and "%d reputation with %s is still missing after the writs and crates found."
      or "%d reputation with %s is still missing after the writs found."):format(rep.short, rep.faction)
  end
  if (rep.receipts or 0) > 0 then
    notes[#notes + 1] = ("Receipts are the dear way to reputation: each comes to about %s for %d (an empty crate, and "
      .. "crates filled for its %d Merchant's Favor). Craftsman's Writ orders count again tomorrow and may cost less.")
      :format(Money((rep.receiptGold + rep.favorGold) / rep.receipts), rep.receiptRep, rep.receiptFavor)
  end
  for _, w in ipairs(rep.warnings) do notes[#notes + 1] = w end
  notes[#notes + 1] = rep.note
  return words, notes
end

----------------------------------------------------------------------
-- Gear upgrades: which crafted items beat what a character wears
--
-- Each piece is scored with rough per-class stat weights and compared with what's in that slot
-- now. The weights are a starting point, not a simulation: they sort obvious upgrades from
-- obvious sidegrades, and every result shows the stat changes so you can judge.
-- Weapons, shields, rings, trinkets and necks are left out.
----------------------------------------------------------------------

-- On Forever an item's "+1% crit" (or hit, dodge, parry) is recorded as 14 points of rating. The
-- weights below for those are per 1%, and are divided by this when scoring.
local RATING_PER_PERCENT = 14
local PERCENT = { CRIT_RATING = true, HIT_RATING = true, DODGE_RATING = true, PARRY_RATING = true }

-- Points per point of each stat, by class (per 1% for the ratings above). Armor is per point.
local WEIGHTS = {
  HUNTER = { AGILITY = 1.0, STAMINA = 0.4, INTELLECT = 0.35, SPIRIT = 0.05, STRENGTH = 0.05,
    ATTACK_POWER = 0.3, RANGED_ATTACK_POWER = 0.45, CRIT_RATING = 10, HIT_RATING = 10, ARMOR = 0.02 },
  ROGUE = { AGILITY = 1.0, STRENGTH = 0.5, STAMINA = 0.4, ATTACK_POWER = 0.45, CRIT_RATING = 10,
    HIT_RATING = 10, ARMOR = 0.02 },
  WARRIOR = { STRENGTH = 1.0, STAMINA = 0.8, AGILITY = 0.6, ATTACK_POWER = 0.45, DEFENSE_SKILL_RATING = 0.8,
    DODGE_RATING = 8, PARRY_RATING = 8, CRIT_RATING = 8, HIT_RATING = 8, ARMOR = 0.05 },
  PALADIN = { STRENGTH = 1.0, STAMINA = 0.6, INTELLECT = 0.5, AGILITY = 0.4, SPIRIT = 0.2,
    SPELL_POWER = 0.5, SPELL_HEALING_DONE = 0.3, ATTACK_POWER = 0.45, CRIT_RATING = 8, ARMOR = 0.03 },
  SHAMAN = { INTELLECT = 0.8, STRENGTH = 0.6, AGILITY = 0.5, STAMINA = 0.5, SPIRIT = 0.4,
    SPELL_POWER = 0.7, SPELL_DAMAGE_DONE = 0.6, SPELL_HEALING_DONE = 0.4, ATTACK_POWER = 0.3, ARMOR = 0.02 },
  DRUID = { AGILITY = 0.7, STRENGTH = 0.6, INTELLECT = 0.6, STAMINA = 0.5, SPIRIT = 0.3,
    SPELL_POWER = 0.5, SPELL_HEALING_DONE = 0.3, ATTACK_POWER = 0.3, ARMOR = 0.02 },
  MAGE = { INTELLECT = 1.0, SPIRIT = 0.5, STAMINA = 0.5, SPELL_POWER = 0.9, SPELL_DAMAGE_DONE = 0.9,
    CRIT_RATING = 8, HIT_RATING = 8, ARMOR = 0.005 },
  PRIEST = { INTELLECT = 1.0, SPIRIT = 0.8, STAMINA = 0.5, SPELL_POWER = 0.8, SPELL_HEALING_DONE = 0.6,
    SPELL_DAMAGE_DONE = 0.5, ARMOR = 0.005 },
  WARLOCK = { INTELLECT = 0.9, STAMINA = 0.8, SPIRIT = 0.4, SPELL_POWER = 0.9, SPELL_DAMAGE_DONE = 0.9,
    ARMOR = 0.005 },
}

-- Armor kinds (item subclass of armor): 1 cloth, 2 leather, 3 mail, 4 plate, and the level
-- from which the class can wear each.
local WEARS = {
  HUNTER = { [1] = 1, [2] = 1, [3] = 40 }, SHAMAN = { [1] = 1, [2] = 1, [3] = 40 },
  WARRIOR = { [1] = 1, [2] = 1, [3] = 1, [4] = 40 }, PALADIN = { [1] = 1, [2] = 1, [3] = 1, [4] = 40 },
  ROGUE = { [1] = 1, [2] = 1 }, DRUID = { [1] = 1, [2] = 1 },
  MAGE = { [1] = 1 }, PRIEST = { [1] = 1 }, WARLOCK = { [1] = 1 },
}

-- Item slot -> the character's equipment slot number.
local GEAR_SLOT = { INVTYPE_HEAD = 1, INVTYPE_SHOULDER = 3, INVTYPE_CHEST = 5, INVTYPE_ROBE = 5,
  INVTYPE_WAIST = 6, INVTYPE_LEGS = 7, INVTYPE_FEET = 8, INVTYPE_WRIST = 9, INVTYPE_HAND = 10, INVTYPE_CLOAK = 15 }

local NICE = { AGILITY = "Agi", STRENGTH = "Str", STAMINA = "Sta", INTELLECT = "Int", SPIRIT = "Spi",
  ARMOR = "armor", ATTACK_POWER = "AP", RANGED_ATTACK_POWER = "RAP", SPELL_POWER = "spell power",
  SPELL_DAMAGE_DONE = "spell damage", SPELL_HEALING_DONE = "healing", CRIT_RATING = "crit",
  HIT_RATING = "hit", DODGE_RATING = "dodge", PARRY_RATING = "parry", DEFENSE_SKILL_RATING = "defense" }

local LEVEL_AHEAD = 5 -- items this many levels above the character still count, as "soon"
local UPGRADE_NOTE = "Scored with rough stat weights for the class, counting the enchant on what's worn (a new "
  .. "piece starts without one). Weapons, rings, trinkets and necks aren't compared."

-- Stat names as enchant lines spell them ("Enchanted: Stamina +2 and Armor +16").
local ENCHANT_STATS = { agility = "AGILITY", strength = "STRENGTH", stamina = "STAMINA", intellect = "INTELLECT",
  spirit = "SPIRIT", armor = "ARMOR", ["attack power"] = "ATTACK_POWER",
  ["ranged attack power"] = "RANGED_ATTACK_POWER", ["spell power"] = "SPELL_POWER",
  healing = "SPELL_HEALING_DONE", ["all stats"] = "ALL" }

-- The stats an enchant adds, from the worn item's "Enchanted: ..." line. Unknown wording adds
-- nothing.
local function enchantStats(line)
  local out = {}
  if type(line) ~= "string" or not line:find("^Enchanted:") then return out end
  local text = line:sub(#"Enchanted:" + 1):gsub(" and ", ",")
  for piece in text:gmatch("[^,]+") do
    local part = piece:lower():match("^%s*(.-)%s*$")
    local n, name = part:match("^%+?(%d+) (.+)$")
    if not n then name, n = part:match("^(.-) %+(%d+)$") end
    local stat = name and ENCHANT_STATS[name:match("^%s*(.-)%s*$")]
    n = tonumber(n)
    if stat == "ALL" then
      for _, k in ipairs({ "AGILITY", "STRENGTH", "STAMINA", "INTELLECT", "SPIRIT" }) do out[k] = (out[k] or 0) + n end
    elseif stat then
      out[stat] = (out[stat] or 0) + n
    end
  end
  return out
end
G.EnchantStats = enchantStats

-- { AGILITY = 4, ARMOR = 45, ... } from an item cache entry.
local function statsOf(item)
  local out = {}
  for k, v in pairs(list(item.stats)) do
    if type(v) == "number" then
      if k == "RESISTANCE0_NAME" then
        out.ARMOR = (out.ARMOR or 0) + v
      else
        local name = type(k) == "string" and k:match("^ITEM_MOD_(.+)_SHORT$")
        if name then out[name] = (out[name] or 0) + v end
      end
    end
  end
  return out
end

local function score(stats, class)
  local w, total = WEIGHTS[class] or {}, 0
  for k, v in pairs(stats) do
    total = total + (w[k] or 0) * (PERCENT[k] and v / RATING_PER_PERCENT or v)
  end
  return total
end

-- A set of stats (statsOf's names) under the game's own names, as other addons read them.
local function gameStats(stats)
  local out = {}
  for k, v in pairs(stats) do
    out[k == "ARMOR" and "RESISTANCE0_NAME" or ("ITEM_MOD_" .. k .. "_SHORT")] = v
  end
  return out
end

-- An addon that weighs gear from the character's own numbers is asked before the rough table above:
-- Huntsman, for the hunter logged in (the user, 2026-12-06, said yes to ranking a hunter's upgrades its
-- way: it counts damage only, by what a point of each stat gives on the character sheet). Returns the
-- gain and whether it calls that an upgrade, or nothing when it isn't there or doesn't judge this
-- character. Only the character logged in: its weights are that character's.
local function askJudge(who, class, new, old)
  if class ~= "HUNTER" or not (ns.PlayerKey and who == ns.PlayerKey()) then return nil end
  local api = _G.HuntsmanAPI
  if type(api) ~= "table" or type(api.Compare) ~= "function" then return nil end
  local ok, gain, up, pct = pcall(api.Compare, gameStats(new), gameStats(old))
  if ok and type(gain) == "number" then
    return gain, up and true or false, "Huntsman", type(pct) == "number" and pct or nil
  end
end

local function diffText(new, old)
  local keys, seen = {}, {}
  for _, t in ipairs({ new, old }) do
    for k in pairs(t) do
      if not seen[k] then
        seen[k] = true
        keys[#keys + 1] = k
      end
    end
  end
  table.sort(keys, function(a, b)
    if (a == "ARMOR") ~= (b == "ARMOR") then return b == "ARMOR" end
    return (NICE[a] or a) < (NICE[b] or b)
  end)
  local parts = {}
  for _, k in ipairs(keys) do
    local d = (new[k] or 0) - (old[k] or 0)
    if d ~= 0 and PERCENT[k] then
      parts[#parts + 1] = ("%+g%% %s"):format(floor(d / RATING_PER_PERCENT * 10 + 0.5) / 10, NICE[k])
    elseif d ~= 0 and NICE[k] then
      parts[#parts + 1] = ("%+d %s"):format(floor(d + 0.5), NICE[k])
    end
  end
  return table.concat(parts, ", ")
end

-- For each character the crafter can make gear for (itself, and your others on the same ruleset
-- and faction): { { who, items = { { id, gain, diff, soon, judge, pct } } } }, the crafter first.
-- entries are the recipe goals: { id, item }.
local function findUpgrades(crafter, entries)
  local wearers = {}
  for key, c in pairs(ns.db.chars) do
    local who = type(c) == "table" and type(c.info) == "table" and c.info or {}
    if c.own and who.classFile and c.gear and type(c.gear.slots) == "table" and next(c.gear.slots)
      and (key == crafter or P.CanShare(crafter, key)) then
      wearers[#wearers + 1] = key
    end
  end
  table.sort(wearers, function(a, b)
    if (a == crafter) ~= (b == crafter) then return a == crafter end
    return a < b
  end)
  local result = {}
  for _, who in ipairs(wearers) do
    local c = ns.db.chars[who]
    local class, level = c.info.classFile, c.info.level or 0
    local wears, worn = WEARS[class] or {}, c.gear.slots
    local found = {}
    for _, e in ipairs(entries) do
      local item = e.item and P.Item(e.item) or {}
      local slot = GEAR_SLOT[item.loc]
      local ok = slot and item.stats
      if ok and item.classID == 4 and wears and item.subID and item.subID >= 1 and item.subID <= 4 then
        ok = wears[item.subID] and wears[item.subID] <= level
      end
      local req = item.req or 0
      if ok and req > level + LEVEL_AHEAD then ok = false end
      -- Binds when picked up: only the crafter can wear what it makes.
      if ok and item.bind == 1 and who ~= crafter then ok = false end
      if ok then
        local new, old = statsOf(item), {}
        local oldSlot = worn[slot] or worn[tostring(slot)]
        local wearing = type(oldSlot) == "table" and oldSlot.id and true or false
        if type(oldSlot) == "table" and oldSlot.id then
          old = statsOf(P.Item(oldSlot.id))
          -- The enchant stays on the old piece, so it counts for what's worn and not for the new one.
          for k, v in pairs(enchantStats(oldSlot.enchant)) do old[k] = (old[k] or 0) + v end
        end
        local gain, up, judge, pct = askJudge(who, class, new, old)
        if gain == nil then
          local base = score(old, class)
          gain = score(new, class) - base
          up = gain > 0.5
          -- How much better than what's worn, as a share of its worth (a piece worth under 10 counts as 10).
          pct = gain / math.max(base, 10)
        end
        if up then
          found[#found + 1] = { id = e.id, gain = floor(gain * 10 + 0.5) / 10, diff = diffText(new, old),
            soon = req > level and req or nil, loc = item.loc, judge = judge,
            -- In whole percent; none with nothing worn there to compare with.
            pct = (wearing and pct) and floor(pct * 100 + 0.5) or nil }
        end
      end
    end
    table.sort(found, function(a, b)
      if (a.soon ~= nil) ~= (b.soon ~= nil) then return b.soon ~= nil end
      if a.gain ~= b.gain then return a.gain > b.gain end
      return a.id < b.id
    end)
    if #found > 0 then result[#result + 1] = { who = who, items = found } end
  end
  return result
end

----------------------------------------------------------------------
-- The catalog: every goal of a profession
----------------------------------------------------------------------

-- Skill levels worth aiming for: the ones that earn a Legacy point (Forever's achievements for
-- reaching 150, 225 and 300 in a profession: Journeyman, Expert and Artisan).
G.LEGACY = { 150, 225, 300 }
-- Secondary professions earn no Legacy point (the user, 2026-11-24): the same rank tops, plain.
G.SECONDARY = { Cooking = true, ["First Aid"] = true, Fishing = true }
local function checkpoints(skill, profession, english)
  local out = {}
  local secondary = G.SECONDARY[english or profession]
  for _, at in ipairs(G.LEGACY) do
    local name
    for _, rank in ipairs(RANKS) do
      if rank[1] == at then name = rank[2] end
    end
    if name and secondary then
      out[#out + 1] = { skill = at, name = ("%s %d: top of %s"):format(profession, at, name),
        lines = { ("The top of %s."):format(name) } }
    elseif name then
      out[#out + 1] = { skill = at, name = ("%s %d: top of %s (Legacy point)"):format(profession, at, name),
        lines = { ("The top of %s. Reaching %d earns a Legacy point."):format(name, at) } }
    else
      out[#out + 1] = { skill = at, name = ("%s %d"):format(profession, at), lines = { "A skill level to plan to." } }
    end
  end
  local ahead = {}
  for _, m in ipairs(out) do
    if m.skill > skill then ahead[#ahead + 1] = m end
  end
  return ahead
end

-- Item IDs that any of your characters wears or carries (bags, bank, mail). Used to tell which
-- recipes have already been crafted: the result is on someone.
local function heldItems()
  local out = {}
  for _, c in pairs(ns.db.chars) do
    if type(c) == "table" then
      for _, slot in pairs(list(c.gear and c.gear.slots)) do
        if type(slot) == "table" and slot.id then out[slot.id] = true end
      end
      for _, where in ipairs({ "bags", "bank", "accountBank" }) do
        for _, it in ipairs(list(c[where] and c[where].items)) do
          if it.id then out[it.id] = true end
        end
      end
      for _, msg in ipairs(list(c.mail and c.mail.messages)) do
        for _, it in ipairs(list(msg.items)) do
          if it.id then out[it.id] = true end
        end
      end
    end
  end
  return out
end

-- Which dropdown group a recipe belongs in: sort order, who, label, kind.
local function sourceGroup(known, src)
  if known then return 0, "", "Recipes you know", "known" end
  local how, sure, who = src.how, src.confirmed, src.who or "?"
  -- Every trainer of a profession teaches the same recipes: one list.
  if how == "trainer" then return 1, "", "Trainers", "trainer" end
  if how == "vendor" then
    local others = src.others or {}
    if sure and #others > 0 then return 3, who, tostring(others[1].name) .. ": " .. who, "currency" end
    -- Every vendor that sells a pattern for gold: one list, a heading per vendor.
    return 2, "", "World vendors", "vendor"
  end
  if how == "ah" then return 4, "", "Auction house", "ah" end
  if how == "quest" then return 7, "", "Quest rewards", "quest" end
  if how == "drop" then return 8, "", "World drops", "drop" end
  if how == "auto" then return 9, "", "Learned with the profession", "auto" end
  return 10, "", "Source not known yet", "unknown"
end

-- Splits a group into tiers: one section per slot at each level, with every stat option in it.
-- The heading says when one of them has already been made.
local function tierSections(ids, tierOf, byId)
  local tiers, order = {}, {}
  for _, id in ipairs(ids) do
    local tier = tierOf[id]
    local k = ("%05d:%05d:%s"):format(tier[1], tier[2], tier[3])
    if not tiers[k] then
      tiers[k] = { tier = tier, ids = {} }
      order[#order + 1] = k
    end
    table.insert(tiers[k].ids, id)
  end
  table.sort(order)
  local out = {}
  for _, k in ipairs(order) do
    local tier, members = tiers[k].tier, tiers[k].ids
    table.sort(members, function(a, b)
      if byId[a].name ~= byId[b].name then return byId[a].name < byId[b].name end
      return a < b
    end)
    local label = ("%s: skill %d%s"):format(tier[3], tier[2], tier[1] > 0 and (", level %d"):format(tier[1]) or "")
    for _, id in ipairs(members) do
      if byId[id].made then
        label = label .. " (made)"
        break
      end
    end
    out[#out + 1] = { label = label, ids = members }
  end
  return out
end

-- Splits a group under the profession window's own headings, in the window's order. Recipes
-- whose heading has no recorded name go under "Other".
-- Splits the vendors' list into one heading per vendor, by name; each one's recipes by skill.
local function vendorSections(ids, vendorOf, byId)
  local found, order = {}, {}
  for _, id in ipairs(ids) do
    local who = vendorOf[id] or "A vendor"
    if not found[who] then
      found[who] = { label = who, ids = {} }
      order[#order + 1] = who
    end
    table.insert(found[who].ids, id)
  end
  table.sort(order)
  local out = {}
  for _, who in ipairs(order) do
    table.sort(found[who].ids, function(a, b)
      local sa, sb = byId[a].skill or 0, byId[b].skill or 0
      if sa ~= sb then return sa < sb end
      if byId[a].name ~= byId[b].name then return byId[a].name < byId[b].name end
      return a < b
    end)
    out[#out + 1] = found[who]
  end
  return out
end

local function categorySections(ids, categoryOf, categories, byId)
  local found, order = {}, {}
  for _, id in ipairs(ids) do
    local cat = categories[categoryOf[id]] or {}
    local name = cat.name or "Other"
    local k = (name == "Other" and "1" or "0") .. ("%06d"):format(cat.order or 9999) .. name
    if not found[k] then
      found[k] = { label = name, ids = {} }
      order[#order + 1] = k
    end
    table.insert(found[k].ids, id)
  end
  table.sort(order)
  local out = {}
  for _, k in ipairs(order) do
    local members = found[k].ids
    table.sort(members, function(a, b)
      local sa, sb = byId[a].skill or 0, byId[b].skill or 0
      if sa ~= sb then return sa < sb end
      if byId[a].name ~= byId[b].name then return byId[a].name < byId[b].name end
      return a < b
    end)
    out[#out + 1] = found[k]
  end
  return out
end

-- Builds a profession's goals for the plan window: targets (every skill checkpoint and recipe),
-- the groups the dropdown lists them in, and each material's name and price. The plan for a
-- goal is added by G.PlanGoal when it's picked. Returns nil if the character doesn't have the
-- profession.
function G.Catalog(key, profession)
  local c = P.Char(key)
  local prof = P.Prof(key, profession)
  if not prof then return nil end
  local recorded = P.Recipes(key, profession) or {}
  local skill, cap = prof.skill or 0, prof.max or 0
  local db = P.RecipeDB(key, profession)
  local english = englishName(key, profession)
  local gathering = GATHERING[english]
  local title = profession .. " goals"
  local plan = { key = key, profession = profession, title = title, skill = skill, cap = cap, unlearned = prof.unlearned,
    gathering = gathering, levels = {}, plans = {}, items = {}, targets = {}, groups = {},
    fromDatabase = recorded.fromDatabase, cache = {} }
  local marks = checkpoints(skill, profession, english)

  -- A crafting profession the built-in recipe data knows nothing about, whose window has never
  -- been opened: nothing can be planned yet. The checkpoints are listed, with what to do.
  if not (recorded.recipes and next(recorded.recipes)) and not gathering then
    plan.summary = "Quartermaster has no built-in recipes for " .. profession .. ". Open the " .. profession
      .. " window once and its recipes will be read from there."
    plan.unrecorded = true
    local ids = {}
    for _, m in ipairs(marks) do
      local id = "skill:" .. m.skill
      plan.targets[#plan.targets + 1] = { id = id, kind = "skill", name = m.name, skill = m.skill, tip = m.lines,
        no = "Quartermaster has no recipes for this profession yet. Open its window once." }
      ids[#ids + 1] = id
    end
    plan.groups[1] = { label = "Skill checkpoints", flat = true, ids = ids }
    return plan
  end

  local market = P.Market(key)
  plan.market = market
  local ctx = sourceContext(key, profession)

  -- ---- every recipe, with its source ---------------------------------------------------
  local held = heldItems()
  local crafted = (c.craftLog and c.craftLog[profession]) or {}
  local entries = {}
  for spell, r in pairs(list(recorded.recipes)) do
    if type(spell) == "number" then
      local ref = db[spell] or {}
      local known = r.known and true or false
      local name = r.name or ref.n or ("recipe " .. spell)
      local src = recipeSource(ctx, spell, r.name, ref)
      local reagents = {}
      for _, g in ipairs(list(r.reagents)) do
        if g.id and g.n then reagents[#reagents + 1] = { g.id, g.n } end
      end
      entries[#entries + 1] = { spell = spell, name = name, item = r.item, known = known, src = src,
        skill = src.skill or ref.s or (ref.d and ref.d[1]),
        -- Made already: you know it, and the item is on one of your characters or in the craft
        -- tally. (An item crafted and then sold or given away can't be seen.)
        made = known and ((r.item and held[r.item]) or crafted[spell] ~= nil) and true or false,
        reagents = reagents, makes = r.min or 1, category = r.category }
      P.Yield()
    end
  end
  table.sort(entries, function(a, b)
    local sa, sb = a.skill or 999, b.skill or 999
    if sa ~= sb then return sa < sb end
    if a.name ~= b.name then return a.name < b.name end
    return a.spell < b.spell
  end)

  -- ---- how far the recorded recipes can take the skill ---------------------------------
  -- As far as any goal goes: the top rank, or a recipe that needs more than that.
  local top = max(cap, RANKS[#RANKS][1])
  for _, e in ipairs(entries) do top = max(top, e.skill or 0) end
  local reach = top
  if not gathering then
    local recipes, skipped = P.BuildRecipes(key, profession, true, market)
    plan.recipes, plan.skipped = recipes, skipped
    local owned = {}
    for item, e in pairs(P.Owned(key)) do owned[item] = e.total end
    reach = P.NewRun(recipes, market, owned, 0):walk(skill, top)
  end
  plan.reach = reach

  -- ---- goals ---------------------------------------------------------------------------
  local targets, groups, byId = plan.targets, plan.groups, {}
  local function whyNot(level)
    if level > reach then return ("No recorded recipe gives skill points past %d yet."):format(reach) end
  end
  local ids = {}
  for _, m in ipairs(marks) do
    local t = { id = "skill:" .. m.skill, kind = "skill", name = m.name, skill = m.skill, tip = m.lines,
      title = ("%s %d to %d"):format(profession, skill, m.skill) }
    -- "no" says why a goal can't be planned yet; goals without it can be picked.
    t.no = whyNot(m.skill)
    if not t.no then t.level = m.skill end
    targets[#targets + 1] = t
    byId[t.id] = t
    ids[#ids + 1] = t.id
  end
  groups[#groups + 1] = { label = "Skill checkpoints", flat = true, ids = ids }

  -- A recipe you don't know whose item needs a character level more than 5 above yours isn't
  -- listed (the user, 2026-11-23). An item whose level isn't known stays.
  local charLevel = P.Info(key).level or 0
  local listed = {}
  for _, e in ipairs(entries) do
    local need = not e.known and e.item and P.ItemLevel(e.item) or nil
    if not (need and need > charLevel + LEVEL_AHEAD) then listed[#listed + 1] = e end
  end
  entries = listed

  -- Recipes you know go in one group. The rest are grouped by where they come from.
  local bySource, order, tierOf, categoryOf, vendorOf = {}, {}, {}, {}, {}
  local categories = list(recorded.categories)
  plan.entries = {}
  for _, e in ipairs(entries) do
    local src = e.src
    local id = "recipe:" .. e.spell
    plan.entries[id] = e
    -- A recipe you know only needs its source said when that's something you've seen yourself.
    local tip = {}
    if e.skill then tip[#tip + 1] = ("Needs %s %d."):format(profession, e.skill) end
    if not e.known or src.confirmed then
      for _, line in ipairs(src.lines) do tip[#tip + 1] = line end
    end
    local t = { id = id, name = e.name, skill = e.skill, known = e.known or nil, icon = e.item, tip = tip,
      cost = (not e.known and src.label ~= "" and src.label) or nil,
      -- The crafted item's quality, for the color of its name.
      q = e.item and P.Item(e.item).q or nil,
      made = e.made or nil,
      -- What one craft takes: { item, count } pairs. Names and prices are in the plan's "items".
      req = #e.reagents > 0 and e.reagents or nil }
    for _, reagent in ipairs(e.reagents) do
      if not plan.items[reagent[1]] then
        local m = matEntry(key, reagent[1], 0, market)
        plan.items[reagent[1]] = { name = m.name, each = m.each, where = m.where }
      end
    end
    if e.known then
      -- The color it has in the profession window right now: 0 orange, 1 yellow, 2 green, 3 grey.
      local d = db[e.spell] and db[e.spell].d
      if d and #d == 4 then
        t.diff = ({ orange = 0, yellow = 1, green = 2, grey = 3 })[P.Color(skill, d)]
      end
    else
      -- What it costs, as numbers, so the window can show live whether you can afford it.
      if src.gold and src.gold > 0 then t.gold = floor(src.gold) end
      for _, o in ipairs(list(src.others)) do
        if o.currency then
          t.cur, t.curN = o.currency, o.n
          break
        end
      end
    end
    if e.skill == nil then
      t.no = "The skill it needs isn't known."
    else
      local level = max(skill, e.skill)
      t.no = whyNot(level)
      if not t.no then t.level = level end
    end
    targets[#targets + 1] = t
    byId[id] = t

    local homes = { { sourceGroup(e.known, src) } }
    -- A recipe you know also stays in its currency vendor's list (greyed once made), so each
    -- tier there shows every option.
    if e.known and src.how == "vendor" and src.confirmed and #list(src.others) > 0 then
      homes[#homes + 1] = { sourceGroup(false, src) }
    end
    for _, home in ipairs(homes) do
      local k = ("%02d:%s:%s"):format(home[1], home[2], home[3])
      if not bySource[k] then
        bySource[k] = { label = home[3], kind = home[4], ids = {} }
        order[#order + 1] = k
      end
      table.insert(bySource[k].ids, id)
    end
    local item = e.item and P.Item(e.item) or {}
    tierOf[id] = { item.req or 0, e.skill or 0, SLOT_NAMES[item.loc] or "Other" }
    categoryOf[id] = e.category
    vendorOf[id] = src.who
  end

  table.sort(order)
  for _, k in ipairs(order) do
    local g = bySource[k]
    if g.kind == "known" then
      table.sort(g.ids, function(a, b)
        if byId[a].name ~= byId[b].name then return byId[a].name < byId[b].name end
        return a < b
      end)
    end
    g.label = ("%s (%d)"):format(g.label, #g.ids)
    local sections
    if g.kind == "currency" then
      sections = tierSections(g.ids, tierOf, byId)
    elseif g.kind == "vendor" then
      sections = vendorSections(g.ids, vendorOf, byId)
    elseif next(categories) and (g.kind == "known" or BY_CATEGORY[english]) then
      -- Under the profession window's own headings ("Stamina Food", "Agility Food"...).
      sections = categorySections(g.ids, categoryOf, categories, byId)
      if #sections <= 1 then sections = nil end
    end
    if sections then
      g.sections, g.ids = sections, {}
      for _, section in ipairs(sections) do
        for _, id in ipairs(section.ids) do g.ids[#g.ids + 1] = id end
      end
    end
    groups[#groups + 1] = g
  end

  -- Craftable upgrades: gear this profession can make at the skill it has now that beats what one
  -- of your characters (on a ruleset and faction it can trade with) wears, now or within a few
  -- levels. Listed right after the checkpoints, one heading per character, best first. A recipe
  -- above the profession's skill isn't listed (the user, 2026-12-06: "remove the upgrades that i
  -- dont have the LW skill for"); one not learned yet that the skill is enough for still is.
  local reachable = {}
  for _, t in ipairs(targets) do
    if t.kind ~= "skill" and not t.no and not t.made and not (t.skill and t.skill > skill) then
      reachable[#reachable + 1] = { id = t.id, item = t.icon }
    end
  end
  local sections, listed, count = {}, {}, 0
  for _, found in ipairs(findUpgrades(key, reachable)) do
    local who = found.who
    local whoInfo = P.Info(who)
    local perSlot, upIds, upPct = {}, {}, {}
    for _, f in ipairs(found.items) do
      local slot = f.loc or "?"
      if (perSlot[slot] or 0) < 3 then -- the best three for each slot
        perSlot[slot] = (perSlot[slot] or 0) + 1
        upIds[#upIds + 1] = f.id
        upPct[#upPct + 1] = f.pct or false
        if not listed[f.id] then
          listed[f.id] = true
          count = count + 1
        end
        local t = byId[f.id]
        local line = ("Upgrade for %s: %s"):format((who:gsub("%-", " ")), f.diff)
        if f.soon then line = line .. (" (wearable at level %d)"):format(f.soon) end
        local tip = { line }
        -- Who weighed it, when that wasn't the rough table.
        if f.judge then
          tip[#tip + 1] = ("Weighed by %s from your own numbers: worth about %s Agility more than what you wear."):format(
            f.judge, ("%g"):format(f.gain))
        end
        for _, old in ipairs(t.tip) do tip[#tip + 1] = old end
        t.tip = tip
      end
    end
    sections[#sections + 1] = { label = ("%s (%s %s)"):format((who:gsub("%-", " ")),
      tostring(whoInfo.class or "?"), tostring(whoInfo.level or "?")), ids = upIds,
      -- For each id, how many percent better than what that character wears (false: nothing worn).
      pct = upPct }
  end
  if count > 0 then
    local all = {}
    for _, section in ipairs(sections) do
      for _, id in ipairs(section.ids) do all[#all + 1] = id end
    end
    table.insert(groups, 2, { label = ("Craftable upgrades (%d)"):format(count), kind = "upgrade",
      sections = sections, ids = all, note = UPGRADE_NOTE })
  end

  -- No goal is picked for you: nothing is worked out (no steps, no cost, no shopping list) until
  -- you pick one. Shown until then:
  if skill >= cap then
    plan.summary = ("%s is at its cap of %d. Train the next rank at a trainer to go further."):format(profession, cap)
  else
    plan.summary = "Pick a goal from the list above."
  end
  return plan
end

----------------------------------------------------------------------
-- One trip per vendor
----------------------------------------------------------------------

-- A goal's steps are the skill plan's (lead), then its own (tail). A vendor purchase among its
-- own is moved up to the first trip the skill plan makes to that vendor: the same item joins
-- that step ("Buy 8 Fine Thread", not 6 now and 2 later), another item goes right after it.
-- Nothing moves past a step that's already done. Returns the two lists as the window should show
-- them; `cache` (kept by the caller, per goal) holds the joined steps so their progress stays.
-- Fewer trips (2026-12-11, the user, sent from Kitta Firewind's tower to Stormwind for a pattern and
-- back to the tower for a recipe: "making me come to stormwind, this tower, back to stormwind, back to
-- this tower, is absurd"; then: "I EXPECT YOU TO BE COMPETENT AND COMPREHENSIVE"). On the steps as
-- shown (the plan itself isn't changed):
--  * A pattern a vendor sells for gold is bought on the first errands (it can be bought before the
--    skill to learn it is there): a "Buy <pattern>" step after the opening errands, or at the step
--    you're on in a plan under way; its learn step becomes "use it from your bags", going nowhere.
--  * Every errand at a place (a trainer's recipe or rank, a vendor's goods or pattern) is done on the
--    first visit to that place where it can be: the same stop is within P.STOP_NEAR, judged where the
--    step really sends you (placeOf, the window's PlaceOf: the nearest trainer or seller now). A recipe
--    needs the skill it's learned at by then, a rank the skill it's trained at (and the rank before it
--    first); goods and patterns can be bought any time.
-- `skill` is the profession's skill when the plan was worked out; `cache` keeps the made steps (so
-- their progress stays); placeOf(step) gives { map, x, y } or nil. Returns the new list.
function G.GroupStops(steps, skill, cache, placeOf)
  cache = cache or {}
  local function spot(step)
    if placeOf then
      local ok, where = pcall(placeOf, step)
      if ok and type(where) == "table" and where.map and where.x then return where end
      if ok then return nil end
    end
    if step.map and step.x then return { map = step.map, x = step.x, y = step.y } end
  end
  local function same(a, b)
    if not (a and b) then return false end
    if P.SameStop then return P.SameStop(a, b) end
    return a.map == b.map and a.x == b.x and a.y == b.y
  end
  -- Vendor patterns: bought up front, learned from the bags.
  local buys, out = {}, {}
  for _, step in ipairs(steps) do
    if step.k == "learn" and step.pattern and step.map and not step.done and not step.noBuy then
      local item = step.pattern
      local buy = cache[item]
      if not buy then
        buy = { k = "buy", item = item, icon = step.icon, n = 1, title = "Buy " .. P.ItemName(item), learns = step.spell,
          sub = tostring(step.where) .. (step.cost and (", " .. Money(step.cost)) or "")
            .. (step.need and (". You can learn it at " .. step.need) or ""),
          map = step.map, x = step.x, y = step.y, where = step.where, at = step.where, unit = step.cost or 0,
          cost = step.cost } -- the price counts until it's bought (StillToSpend)
        local used = {}
        for k, v in pairs(step) do used[k] = v end
        used.map, used.x, used.y, used.where, used.pattern, used.at, used.cost = nil, nil, nil, nil, nil, nil, nil
        used.sub = "Use the pattern from your bags" .. (step.need and (" (it needs " .. step.need .. ")") or "")
        cache[item] = buy
        cache[step] = used
      end
      buys[#buys + 1] = buy
    end
    out[#out + 1] = cache[step] or step
  end
  if #buys > 0 then
    local at = 1
    while out[at] and (out[at].done or out[at].k == "collect" or out[at].k == "buy" or out[at].k == "bank") do
      at = at + 1
    end
    for i = #buys, 1, -1 do table.insert(out, at, buys[i]) end
  end
  -- What may move, and what it needs by then.
  local function movable(step)
    if step.done then return false end
    if step.k == "learn" then return step.teach ~= nil end
    if step.k == "rank" then return true end
    if step.k == "buy" then return step.map ~= nil or step.at ~= nil end
    return false
  end
  local i = 1
  while i <= #out do
    local step = out[i]
    local here = movable(step) and spot(step)
    if here then
      -- A rank never goes before the rank ahead of it.
      local lastRank = 0
      if step.k == "rank" then
        for j = 1, i - 1 do
          if out[j].k == "rank" and not out[j].done then lastRank = j end
        end
      end
      local reached, target = skill or 0, nil
      for j = 1, i - 1 do
        local before = out[j]
        if not target and not before.done and before.k ~= "sell" and j >= lastRank and same(spot(before), here) then
          local ok = true
          if step.k == "learn" then ok = (step.need or 0) <= reached
          elseif step.k == "rank" then ok = (step.at or 0) <= reached end
          if ok then target = j end
        end
        if before.k == "craft" and type(before.skill) == "number" and before.skill > reached then reached = before.skill end
      end
      if target then
        -- After the errands already at that stop.
        local put = target
        while put + 1 < i and same(spot(out[put + 1]), here) do put = put + 1 end
        if put + 1 < i then
          table.remove(out, i)
          table.insert(out, put + 1, step)
        end
      end
    end
    i = i + 1
  end
  return out
end

function G.FoldBuys(lead, tail, cache)
  local function vendorBuy(step)
    return step.k == "buy" and step.item and step.at and step.unit and not step.done
  end
  local tripAt, sameItem = {}, {}
  for i, step in ipairs(lead) do
    if vendorBuy(step) then
      if not tripAt[step.at] then tripAt[step.at] = i end
      local key = step.at .. "|" .. tostring(step.item)
      if not sameItem[key] then sameItem[key] = i end
    end
  end
  if not next(tripAt) then return lead, tail end
  local joined, after, rest, moved = {}, {}, {}, false
  for _, step in ipairs(tail) do
    local key = vendorBuy(step) and (step.at .. "|" .. tostring(step.item))
    if key and sameItem[key] then
      local i = sameItem[key]
      joined[i] = joined[i] or {}
      table.insert(joined[i], step)
      moved = true
    elseif key and tripAt[step.at] then
      local i = tripAt[step.at]
      after[i] = after[i] or {}
      table.insert(after[i], step)
      moved = true
    else
      rest[#rest + 1] = step
    end
  end
  if not moved then return lead, tail end
  local out = {}
  for i, step in ipairs(lead) do
    local extra = joined[i]
    if extra then
      local key = step.at .. "|" .. tostring(step.item)
      local seen = cache[key]
      local n, gold = step.n or 0, (step.n or 0) * step.unit
      for _, more in ipairs(extra) do
        n = n + (more.n or 0)
        gold = gold + (more.n or 0) * more.unit
      end
      if not (seen and seen.base == step and seen.n == n) then
        local both = {}
        for k, v in pairs(step) do both[k] = v end
        both.n = n
        if step.target then both.target = step.target + (n - (step.n or 0)) end
        local guess = step.guess or extra[1].guess
        both.title = ("Buy %d %s"):format(n, P.ItemName(step.item))
        both.sub = step.at .. ", " .. (guess and "about " or "") .. Money(gold) .. (guess and " (estimate)" or "")
        seen = { base = step, n = n, step = both }
        cache[key] = seen
      end
      out[#out + 1] = seen.step
    else
      out[#out + 1] = step
    end
    for _, more in ipairs(after[i] or {}) do out[#out + 1] = more end
  end
  return out, rest
end

----------------------------------------------------------------------
-- One goal's plan
----------------------------------------------------------------------

-- A goal's cost in parts, for the window to show with the gold you have at that moment:
-- { total = copper, parts = { { label, copper } }, notes = { text } }.
local function costsOf(level, skill, to, profession)
  local out = { total = floor((level.cost or 0) + 0.5), parts = {}, notes = {} }
  if to > skill and (level.cost or 0) > 0 then
    out.parts[1] = { ("Leveling %s %d to %d"):format(profession, skill, to), floor(level.cost + 0.5) }
  end
  -- What comes back from what the leveling makes is filled in by settle (it goes by the choice in use).
  for _, note in ipairs(list(level.notes)) do out.notes[#out.notes + 1] = note end
  return out
end

-- A crafting profession's plan to a skill by the route that choice goes by (P.RouteOf: least
-- net cost after a vendor has paid for the crafts, or least gold laid out), with the steps for
-- what's done with the crafts (mode) put in after each batch.
local function levelEntry(plan, level, mode)
  local route = P.RouteOf(mode)
  local skillPlan = P.PlanSkill(plan.key, plan.profession, level,
    { market = plan.market, recipes = plan.recipes, skipped = plan.skipped, sell = route == "sell" and "vendor" or nil })
  if not skillPlan then return nil end
  local steps, mats, summary, notes = delivery(skillPlan, plan.key, plan.market)
  local entry = { steps = steps, mats = mats, summary = summary, base = summary, to = skillPlan.to,
    cost = skillPlan.cost.total, plan = skillPlan, notes = notes, mode = "keep", route = route, v = G.LEVEL_FORMAT }
  G.SetMode(entry, mode)
  return entry, skillPlan
end

-- The plan to a skill, worked out once and then shared by every goal that needs that skill.
-- needPlan: the caller builds on the skill plan itself (a recipe goal's own steps), not only on
-- its steps. A level put back from before a /reload has its steps but not the skill plan
-- behind them: it's kept for a goal that needs only the steps, and worked out afresh (the
-- goals standing on it with it) for one that needs more.
local function levelPlan(plan, level, needPlan)
  local have = plan.levels[level]
  if have and (plan.plans[level] or not needPlan) then return have, plan.plans[level] end
  if have then
    for _, t in ipairs(plan.targets or {}) do
      if t.level == level and t.planned then t.planned, t.compare, t.compared = nil, nil, nil end
    end
  end
  local key, profession, skill = plan.key, plan.profession, plan.skill
  local entry, skillPlan
  if plan.gathering then
    -- Skill here comes from doing it, so the "plan" to a level is one step: keep going until
    -- you're there. Recipes (bait, smelting) are still planned from what's in the bags.
    if not plan.gatherBase and plan.recipes == nil and P.Recipes(key, profession) then
      plan.gatherBase = P.PlanSkill(key, profession, skill, { market = plan.market }) or false
    end
    skillPlan = plan.gatherBase and copy(plan.gatherBase) or { learns = {} }
    skillPlan.to = level
    local verb, doing = plan.gathering[1], plan.gathering[2]
    local steps = {}
    local function upTo(to)
      if to > skill then
        steps[#steps + 1] = { k = "craft", profession = profession, skill = to,
          title = ("%s until %s %d"):format(verb, profession, to),
          sub = "This skill comes from " .. doing .. ", not from crafting" }
      end
    end
    -- Past the cap: each rank is trained when the skill gets to where it stops.
    for _, rank in ipairs(P.Ranks(key, profession, plan.cap, level)) do
      upTo(rank.cap)
      steps[#steps + 1] = rankStep(profession, rank)
    end
    upTo(level)
    entry = { steps = steps, mats = {}, cost = 0, to = level, v = G.LEVEL_FORMAT,
      summary = "Nothing to buy: this skill comes from " .. doing .. "." }
  else
    plan.mode = plan.mode or P.Crafts()
    entry, skillPlan = levelEntry(plan, level, plan.mode)
  end
  plan.levels[level], plan.plans[level] = entry, skillPlan
  return entry, skillPlan
end

-- The steps after the skill is reached: earn any Merchant's Favor the pattern costs, learn the
-- recipe, get materials for one, craft it.
-- Returns the steps, the materials, the gold it adds, the costs that aren't gold, and the Favor
-- plan (or nil).
-- With `carry` (several goals planned together), materials come out of carry.inv, what's left
-- goes back into it for the next goal, and any Merchant's Favor is earned once for all of them
-- beforehand (so not here).
-- How many of a recipe goal to craft: what the count box beside its dropdown says (the user,
-- 2026-11-24), 1 unless set. plan.counts is the profession's saved planPrefs counts.
G.MAX_COUNT = 200
function G.Count(plan, id)
  local n = type(plan) == "table" and type(plan.counts) == "table" and tonumber(plan.counts[tostring(id)]) or 1
  n = floor(n)
  if n < 1 then n = 1 elseif n > G.MAX_COUNT then n = G.MAX_COUNT end
  return n
end

local function tail(plan, skillPlan, e, first, carry, count)
  local key, market, src = plan.key, plan.market, e.src
  count = count or 1
  local run = skillPlan.final
  local ahPlace = P.AuctionHouse(key)
  local steps, gold, others, earn, rep = {}, 0, {}, nil, nil
  local inventory = (carry and carry.inv) or (run and run.inv) or {}
  local already = {}
  for _, l in ipairs(skillPlan.learns) do already[l.spell] = true end
  local learning = not e.known and not already[e.spell] and not (carry and carry.learned[e.spell])
  if learning then
    local how = src.how
    local step = { k = "learn", spell = e.spell, icon = e.item, title = "Learn " .. e.name }
    if how == "trainer" then step.teach, step.prof = e.spell, plan.profession end
    -- The skill it's learned at (G.GroupStops).
    step.need = src.skill or e.skill
    if how == "trainer" and src.confirmed then
      step.sub = tostring(src.who) .. inZone(src.zone) .. ", " .. Money(src.gold)
      gold = gold + src.gold
      step.cost = (src.gold or 0) > 0 and src.gold or nil
      put(step, place(src))
    elseif how == "vendor" and src.confirmed then
      step.sub = ("Buy the pattern from %s%s, %s"):format(tostring(src.who), inZone(src.zone), src.label)
      gold = gold + (src.gold or 0)
      step.cost = (src.gold or 0) > 0 and src.gold or nil
      others = list(src.others)
      put(step, place(src))
      -- A pattern for gold alone can be bought on the first trip through town (G.GroupStops).
      if #others == 0 and not repNeeded(key, src) then
        local ref = P.RecipeRef and P.RecipeRef(e.spell)
        step.pattern = src.item or (ref and ref.p) or nil
      end
      -- A vendor that asks for a standing: the cheapest writs to earn the reputation come first.
      local wanted = 0
      for _, o in ipairs(others) do
        if o.currency == FAVOR then wanted = wanted + (o.n or 0) end
      end
      local faction, standing = repNeeded(key, src)
      if faction and not carry then
        rep = G.PlanRep(key, faction, standing, copy(inventory), market, plan.cache, wanted)
        if rep.have ~= nil and rep.left <= 0 then
          rep = nil
        else
          for _, s in ipairs(repSteps(rep, key, first)) do steps[#steps + 1] = s end
          gold = gold + rep.gold
          inventory = rep.inventory
          -- Receipts are bought with Favor too: it's earned with the pattern's.
          wanted = wanted + (rep.favor or 0)
        end
      end
      -- A pattern paid for in Merchant's Favor: the cheapest crates to earn what's missing come
      -- next, from what's left after the skill plan.
      if not carry and wanted > P.Currency(key, FAVOR) then
        earn = rep and rep.earn or G.PlanFavor(key, wanted, copy(inventory), market, plan.cache)
        for _, s in ipairs(favorSteps(earn, key, first and not rep)) do steps[#steps + 1] = s end
        gold = gold + earn.gold
        inventory = earn.inventory
      end
      -- Then the receipts that Favor buys, and whatever reputation is still to find.
      if rep then
        for _, s in ipairs(repTail(rep)) do steps[#steps + 1] = s end
      end
    elseif how == "ah" then
      step.sub = "Buy the pattern at the auction house (it's on your shopping list), about " .. Money(src.gold)
      gold = gold + src.gold
      put(step, place(withWho(ahPlace, "Auction house")))
      step.near = "auctioneer"
    elseif how == "auto" then
      step = nil
    else
      step.sub = src.lines[1] or "Where to learn it isn't known"
      -- No gold gets this recipe: the window says so beside the cost.
      if src.bound then step.noBuy = true end
      -- A trainer or vendor you haven't opened, when another addon knows where it stands.
      put(step, place(src))
    end
    if step then steps[#steps + 1] = step end
  end

  -- Materials for the crafts wanted, from what's left after the skill plan.
  local sim = P.NewRun(run and run.recipes or {}, market, inventory, 0, run and run.noMake)
  sim.whole = true
  sim.learned = copy((carry and carry.learned) or (run and run.learned) or {})
  local ops, short = {}, {}
  for _, reagent in ipairs(e.reagents) do
    local want = reagent[2] * count
    if not sim:acquire(reagent[1], want, sim.inv, ops) then short[#short + 1] = { reagent[1], want } end
  end
  -- A camp station it's made beside, unless the plan already has one by now.
  -- So does a tool (a Runed Silver Rod), which is kept.
  local station
  sim.placed = copy((carry and carry.placed) or (run and run.placed) or {})
  for _, need in ipairs(P.Needs(key, plan.profession, e.spell) or {}) do
    if not need[2] and not sim.placed[need[1]] then station = need[1] end
  end
  local _, _, missing = sim:equip({ needs = P.Needs(key, plan.profession, e.spell) }, sim.inv, ops, true,
    skillPlan.to or plan.skill or 0)
  for _, item in ipairs(missing or {}) do
    if item ~= station then short[#short + 1] = { item, 1 } end
  end
  -- A tool's own recipe, learned first when that's how the tool is had.
  for _, maker in ipairs(sim.toolLearns) do
    local l = maker.learn
    gold = gold + l.cost
    steps[#steps + 1] = { k = "learn", spell = maker.spell, icon = maker.item, title = "Learn " .. maker.name,
      cost = (not l.unknownCost and (l.cost or 0) > 0) and l.cost or nil,
      sub = l.unknownCost and ("At " .. P.A(plan.profession) .. " trainer. What it costs isn't known until you open one")
        or ((l.who and (l.who .. ", ") or "") .. Money(l.cost)) }
  end
  local need, made, madeOrder = {}, {}, {}
  -- The goal's own vendor buys go first, before any trip for crates or reputation, so town is
  -- left once with everything bought.
  local trips = {}
  local owned = P.Owned(key)
  local function up(n) return floor(n + 0.4999 + 0.5) end
  for _, op in ipairs(ops) do
    if op[1] == "buy" then
      local item, n, source, unit = op[2], up(op[3]), op[4], op[5]
      need[item] = (need[item] or 0) + n
      gold = gold + n * unit
      -- Auction house buys are in the materials list, bought with everything else at the start.
      if source == "vendor" then
        local v = market.vendors[item]
        local npc = v.spot or (v.npc and P.Npc(v.npc)) or {}
        local step = { k = "buy", item = item, icon = item, n = n, title = ("Buy %d %s"):format(n, P.ItemName(item)),
          sub = (v.name or "a vendor") .. inZone(npc.zone and (npc.subzone or npc.zone)) .. ", "
            .. (v.guess and "about " or "") .. Money(n * unit) .. (v.guess and " (estimate)" or "") }
        if first and not earn and not rep and not carry then step.target = ((owned[item] or {}).total or 0) + n end
        -- So the same purchase can be folded into one step: with an earlier trip to the same
        -- vendor (G.FoldBuys), or across several goals.
        step.unit, step.guess = unit, v.guess
        step.at = (v.name or "a vendor") .. inZone(npc.zone and (npc.subzone or npc.zone))
        trips[#trips + 1] = put(step, place({ map = npc.map, x = npc.x, y = npc.y, who = v.name }))
      end
    elseif op[1] == "use" then
      need[op[2]] = (need[op[2]] or 0) + up(op[3])
    elseif op[1] == "make" then
      if not made[op[2]] then madeOrder[#madeOrder + 1] = op[2] end
      made[op[2]] = (made[op[2]] or 0) + up(op[3])
    end
  end
  local bySpell = {}
  for _, r in ipairs(sim.recipes) do bySpell[r.spell] = r end
  for _, spell in ipairs(madeOrder) do
    local r = bySpell[spell]
    local from = {}
    for _, reagent in ipairs(r.reagents) do from[#from + 1] = P.ItemName(reagent[1]) end
    steps[#steps + 1] = { k = "make", spell = spell, n = made[spell], icon = r.item,
      title = ("Make %d %s"):format(made[spell], r.name), sub = "From " .. table.concat(from, ", ") }
  end
  for _, reagent in ipairs(short) do
    local item, n = reagent[1], reagent[2]
    need[item] = (need[item] or 0) + n
    steps[#steps + 1] = { k = "buy", item = item, icon = item, n = n,
      title = ("Get %d %s"):format(n, P.ItemName(item)),
      sub = P.HasAuctions() and "No price is known: not at a recorded vendor or in your auction scans"
        or "Not sold by any vendor you've visited" }
  end
  if station then steps[#steps + 1] = stationStep(station) end
  steps[#steps + 1] = { k = "make", spell = e.spell, n = count, icon = e.item,
    title = count > 1 and ("Craft %d %s"):format(count, e.name) or ("Craft " .. e.name),
    sub = carry and "One of your goals" or "The goal of this plan" }
  if carry then
    carry.placed = sim.placed
    -- What's left, and what's now been learned and made, for the next goal.
    if e.item then sim.inv[e.item] = (sim.inv[e.item] or 0) + (e.makes or 1) * count end
    sim.learned[e.spell] = true
    carry.inv, carry.learned = sim.inv, sim.learned
  end
  -- The crates and what goes in them count as materials too, and so do writs and their items.
  for _, part in ipairs({ earn or false, rep or false }) do
    if part then
      for _, rows in ipairs({ part.buys, part.uses }) do
        for _, row in ipairs(rows) do need[row.item] = (need[row.item] or 0) + row.n end
      end
    end
  end
  -- A pattern bought at the auction house goes on the shopping list too.
  local pattern = learning and src.how == "ah" and src.item or nil
  if pattern then need[pattern] = (need[pattern] or 0) + 1 end
  local mats = {}
  for item, n in pairs(need) do
    local m = matEntry(key, item, n, market, true)
    m.name = nameOf(item)
    mats[#mats + 1] = m
  end
  table.sort(mats, function(a, b)
    if a.name ~= b.name then return a.name < b.name end
    return a.item < b.item
  end)
  for _, m in ipairs(mats) do
    if m.item == pattern then m.name = P.Item(m.item).name or ("Pattern: " .. e.name) end
  end
  for i, st in ipairs(trips) do table.insert(steps, i, st) end
  return steps, mats, gold, others, earn, rep
end

-- Works out the plan for one goal and puts it on the goal: its level (the skill to reach first,
-- whose steps are in plan.levels), tail (its own steps), mats, summary and costs.
-- Returns the goal, or nil if there's no such goal.
-- Several goals picked together, as one goal of its own ("3 goals: A, B, C"). Its plan is
-- worked out by G.PlanMulti.
function G.NewMulti(plan, ids)
  local names, level, kept = {}, plan.skill or 0, {}
  for _, id in ipairs(ids) do
    for _, t in ipairs(plan.targets) do
      if t.id == id and not t.no and t.level then
        kept[#kept + 1] = id
        names[#names + 1] = t.kind == "skill" and (plan.profession .. " " .. t.skill) or t.name
        level = max(level, t.level)
      end
    end
  end
  local name = ("%d goals: %s"):format(#kept, table.concat(names, ", "))
  return { id = "multi", kind = "multi", ids = kept, name = name, title = name, level = level }
end

-- Works out one plan for several goals: the skill plan to the highest skill any of them needs,
-- then each recipe in turn, each using what's left after the one before, so nothing is bought
-- twice. Merchant's Favor for all of them is earned in one go, and purchases at the same
-- vendor are folded into one step.
function G.PlanMulti(plan)
  local m = plan.multi
  if not m or m.planned or m.no then return m end
  local key, profession, skill, market = plan.key, plan.profession, plan.skill, plan.market
  local goals, byId = {}, {}
  for _, t in ipairs(plan.targets) do byId[t.id] = t end
  local top = skill
  for _, id in ipairs(m.ids) do
    local t = byId[id]
    if t and not t.no and t.level then
      goals[#goals + 1] = t
      top = max(top, t.level)
    end
  end
  if #goals == 0 then
    m.no = "None of these goals can be planned right now."
    return m
  end
  local level, skillPlan = levelPlan(plan, top, true)
  if level.to < top then
    m.no = ("No recorded recipe gives skill points past %d yet."):format(level.to)
    return m
  end
  m.level = top
  table.sort(goals, function(a, b)
    if (a.skill or 0) ~= (b.skill or 0) then return (a.skill or 0) < (b.skill or 0) end
    return a.id < b.id
  end)
  local run = skillPlan.final
  local carry = { inv = copy(run and run.inv or {}), learned = copy(run and run.learned or {}),
    placed = copy(run and run.placed or {}) }
  local first = #level.steps == 0
  local already = {}
  for _, l in ipairs(skillPlan.learns) do already[l.spell] = true end

  -- Merchant's Favor: what all the patterns cost together, earned once.
  local steps, gold, earn, favorName = {}, 0, nil, "Merchant's Favor"
  -- Errands are grouped by where they happen, and every craft comes after them, so no place is
  -- visited twice: the goals' vendor buys and trainers, then the crates (fill, hand in), then
  -- the patterns that cost the Favor (bought where it's earned), then the crafting.
  local crateTrip, townLearns, favorLearns = {}, {}, {}
  local wanted = 0
  local repFaction, repStanding, rep
  for _, t in ipairs(goals) do
    local e = plan.entries and plan.entries[t.id]
    if e and not e.known and not already[e.spell] and e.src.how == "vendor" and e.src.confirmed then
      -- The highest standing any of the patterns' vendors asks for.
      local faction, standing = repNeeded(key, e.src)
      if faction and (not repFaction or faction == repFaction) then
        repFaction, repStanding = faction, higher(repStanding, standing)
      end
      for _, o in ipairs(list(e.src.others)) do
        if o.currency == FAVOR then
          wanted = wanted + (o.n or 0)
          favorName = o.name or favorName
        end
      end
    end
  end
  local need = {} -- item -> material entry, summed over every goal
  local function addNeed(entry)
    local old = need[entry.item]
    if old then old.need = old.need + entry.need else need[entry.item] = entry end
  end
  local function addRows(part)
    for _, rows in ipairs({ part.buys, part.uses }) do
      for _, row in ipairs(rows) do
        local entry = matEntry(key, row.item, row.n, market, true)
        entry.name = nameOf(row.item)
        addNeed(entry)
      end
    end
  end
  -- Reputation for all of them, earned once, before the Favor.
  if repFaction then
    rep = G.PlanRep(key, repFaction, repStanding, copy(carry.inv), market, plan.cache, wanted)
    if rep.have ~= nil and rep.left <= 0 then
      rep = nil
    else
      for _, st in ipairs(repSteps(rep, key, first)) do steps[#steps + 1] = st end
      gold = gold + rep.gold
      carry.inv = rep.inventory
      addRows(rep)
      -- Receipts are bought with Favor too: it's earned with the patterns'.
      wanted = wanted + (rep.favor or 0)
    end
  end
  if wanted > P.Currency(key, FAVOR) then
    earn = rep and rep.earn or G.PlanFavor(key, wanted, copy(carry.inv), market, plan.cache)
    for _, st in ipairs(favorSteps(earn, key, first and not rep)) do crateTrip[#crateTrip + 1] = st end
    gold = gold + earn.gold
    carry.inv = earn.inventory
    addRows(earn)
  end
  -- Then the receipts that Favor buys, and whatever reputation is still to find, on the same trip.
  if rep then
    for _, st in ipairs(repTail(rep)) do crateTrip[#crateTrip + 1] = st end
  end

  -- Each recipe in turn.
  local buys, buyOrder, body, otherCosts, recipes = {}, {}, {}, {}, 0
  local unsure = false
  for _, t in ipairs(goals) do
    local e = plan.entries and plan.entries[t.id]
    if e then
      recipes = recipes + 1
      local tailSteps, mats, extra, others = tail(plan, skillPlan, e, first, carry, G.Count(plan, t.id))
      gold = gold + extra
      for _, st in ipairs(tailSteps) do
        if st.k == "buy" and st.unit then
          local k = st.item .. ":" .. tostring(st.at)
          if not buys[k] then
            buys[k] = st
            buyOrder[#buyOrder + 1] = k
          else
            buys[k].n = buys[k].n + st.n
          end
        elseif st.k == "learn" and st.near ~= "auctioneer" then
          local forFavor = false
          for _, o in ipairs(list(e.src.others)) do
            if o.currency == FAVOR then forFavor = true end
          end
          local to = forFavor and favorLearns or townLearns
          to[#to + 1] = st
        else
          body[#body + 1] = st
        end
      end
      for _, entry in ipairs(mats) do addNeed(entry) end
      for _, o in ipairs(others) do
        if o.currency ~= FAVOR or not earn then otherCosts[#otherCosts + 1] = o end
      end
      if not e.known and (e.src.how == "drop" or e.src.how == "quest" or e.src.how == "unknown" or not e.src.confirmed) then
        unsure = true
      end
    end
    P.Yield()
  end
  -- One trip to each vendor for everything the goals need there.
  local owned = P.Owned(key)
  for _, k in ipairs(buyOrder) do
    local st = buys[k]
    st.title = ("Buy %d %s"):format(st.n, P.ItemName(st.item))
    st.sub = st.at .. ", " .. (st.guess and "about " or "") .. Money(st.n * st.unit) .. (st.guess and " (estimate)" or "")
    if first and not earn and not rep then st.target = ((owned[st.item] or {}).total or 0) + st.n end
    st.unit, st.at, st.guess = nil, nil, nil
    steps[#steps + 1] = st
  end
  for _, part in ipairs({ townLearns, crateTrip, favorLearns, body }) do
    for _, st in ipairs(part) do steps[#steps + 1] = st end
  end

  local mats = {}
  for _, entry in pairs(need) do mats[#mats + 1] = entry end
  table.sort(mats, function(a, b)
    if a.name ~= b.name then return a.name < b.name end
    return a.item < b.item
  end)

  local total = level.cost + gold
  local costs = costsOf(level, skill, top, profession)
  local summary = ("Cost %s. You have %s."):format(Money(total), Money(P.Gold(key)))
  if earn and earn.crateCount > 0 then
    costs.parts[#costs.parts + 1] = { ("%d crate%s for %d %s"):format(earn.crateCount, plural(earn.crateCount),
      earn.need, favorName), floor(earn.gold + 0.5) }
    summary = summary .. (" That includes about %s for %d crate%s, to earn the %d %s these%s cost.")
      :format(Money(earn.gold), earn.crateCount, plural(earn.crateCount), earn.need, favorName,
        rep and (rep.favor or 0) > 0 and " and the receipts" or "")
  end
  local repNotes
  if rep then
    local words
    words, repNotes = repWords(rep)
    summary = summary .. words
    costs.parts[#costs.parts + 1] = repPart(rep)
  end
  local rest = gold - (earn and earn.gold or 0) - (rep and rep.gold or 0)
  if rest > 0.5 then
    costs.parts[#costs.parts + 1] = { ("Learning and materials for %d item%s"):format(recipes, plural(recipes)),
      floor(rest + 0.5) }
  end
  costs.total = floor(total + 0.5)
  if earn and earn.short > 0 then
    costs.notes[#costs.notes + 1] = ("Crates for %d of the %d %s couldn't be found or priced.")
      :format(earn.short, earn.need, favorName)
  end
  for _, o in ipairs(otherCosts) do
    costs.notes[#costs.notes + 1] = ("Also %s %s."):format(tostring(o.n), tostring(o.name))
  end
  if unsure then costs.notes[#costs.notes + 1] = "Where to learn one of these isn't confirmed." end
  if earn then
    for _, w in ipairs(earn.warnings) do costs.notes[#costs.notes + 1] = w end
    costs.notes[#costs.notes + 1] = earn.note
  end
  for _, note in ipairs(repNotes or {}) do costs.notes[#costs.notes + 1] = note end
  m.tail, m.mats, m.summary, m.costs, m.planned = steps, (#mats > 0 and mats or nil), summary, costs, true
  settle(m, level)
  return m
end

-- Turns a profession over to another of the three choices for what's made. Between "vendor"
-- and "disenchant" (one route) nothing is worked out: every level's sell steps are swapped in
-- place (G.SetMode) and every worked-out goal is brought round, so the route, the materials and
-- all progress stay. To or from "keep" the other route's levels come in (plan.sides: each
-- route's levels and skill plans, kept side by side), and the goals are marked to be put
-- together again from them. Returns true when the picked goal can be shown without working
-- out a skill plan.
function G.Switch(plan, mode)
  if type(plan) ~= "table" or plan.gathering or plan.fixed or type(plan.levels) ~= "table" then return false end
  local from, to = P.RouteOf(plan.mode or mode), P.RouteOf(mode)
  plan.sides = type(plan.sides) == "table" and plan.sides or {}
  plan.sides[from] = plan.sides[from] or { levels = plan.levels, plans = plan.plans or {} }
  if from ~= to then
    local side = plan.sides[to] or { levels = {}, plans = {} }
    plan.sides[to] = side
    plan.levels, plan.plans = side.levels, side.plans
  end
  for _, entry in pairs(plan.levels) do
    if type(entry) == "table" and entry.mode ~= nil and entry.mode ~= mode then G.SetMode(entry, mode) end
  end
  plan.mode = mode
  if from == to then
    for _, t in ipairs(plan.targets or {}) do
      if t.planned and t.level then settle(t, plan.levels[t.level]) end
    end
    local m = plan.multi
    if type(m) == "table" and m.planned and m.level then settle(m, plan.levels[m.level]) end
    return true
  end
  local ready = false
  for _, t in ipairs(plan.targets or {}) do
    if t.planned and t.level then t.planned, t.tail, t.mats = nil, nil, nil end
    if t.id == plan.selected and t.level and plan.levels[t.level]
      and (t.kind == "skill" or plan.plans[t.level]) then ready = true end
  end
  if plan.multi then
    plan.multi = G.NewMulti(plan, plan.multi.ids)
    plan.picked = plan.multi.ids
    ready = false
  end
  return ready
end

-- What a worked-out goal nets with each of the three choices, to compare: t.compare[mode], the
-- gold laid out less what comes back that way. The goal's own route gives its figures at once
-- (settle); this works the other route out too, once, and keeps it (plan.sides), so that
-- switching to it afterwards shows it without working anything out.
function G.Compare(plan, id)
  if id == "multi" or plan.gathering then return nil end
  local t
  for _, target in ipairs(plan.targets or {}) do
    if target.id == id then t = target end
  end
  if not t or not t.planned or not t.level or type(t.costs) ~= "table" then return nil end
  local level = plan.levels[t.level]
  if type(level) ~= "table" or level.route == nil then return nil end
  settle(t, level)
  local other = level.route == "keep" and "sell" or "keep"
  plan.sides = type(plan.sides) == "table" and plan.sides or {}
  plan.sides[level.route] = plan.sides[level.route] or { levels = plan.levels, plans = plan.plans }
  local side = plan.sides[other] or { levels = {}, plans = {} }
  plan.sides[other] = side
  local entry, skillPlan = side.levels[t.level], side.plans[t.level]
  if not (entry and skillPlan) then
    entry, skillPlan = levelEntry(plan, t.level, other == "keep" and "keep" or "vendor")
    if entry then side.levels[t.level], side.plans[t.level] = entry, skillPlan end
  end
  if entry and entry.to >= t.level then
    -- Everything but the leveling (the goal's own pattern and materials) is taken as the same.
    compareInto(t.compare, entry, t.costs.total - (level.cost or 0) + (entry.cost or 0))
  end
  t.compared = true
  return t.compare
end

function G.PlanGoal(plan, id)
  if id == "multi" then return G.PlanMulti(plan) end
  local t
  for _, target in ipairs(plan.targets) do
    if target.id == id then t = target end
  end
  if not t then return nil end
  if t.no or t.planned or not t.level then return t end
  local key, profession, skill = plan.key, plan.profession, plan.skill
  local level, skillPlan = levelPlan(plan, t.level, t.kind ~= "skill")
  if level.to < t.level then
    -- The recipes ran out before this skill.
    t.no = ("No recorded recipe gives skill points past %d yet."):format(level.to)
    t.level = nil
    return t
  end
  local goldHave = P.Gold(key)
  if t.kind == "skill" then
    t.summary = level.summary
    t.costs = costsOf(level, skill, t.level, profession)
  else
    local e = plan.entries[id]
    local src = e.src
    local count = G.Count(plan, id)
    local steps, mats, extraGold, others, earn, rep = tail(plan, skillPlan, e, #level.steps == 0, nil, count)
    local total = level.cost + extraGold
    local summary = ("Cost %s. You have %s."):format(Money(total), Money(goldHave))
    local costs = costsOf(level, skill, t.level, profession)
    local unsure = not e.known and (src.how == "drop" or src.how == "quest" or src.how == "unknown"
      or not src.confirmed)
    for _, o in ipairs(others) do
      local have = o.currency and P.Currency(key, o.currency) or nil
      local isFavor = earn and o.currency == FAVOR
      if isFavor and earn.crateCount == 0 then
        summary = summary .. (" Also %s %s (you have %d). No crates to earn it could be found or priced.")
          :format(tostring(o.n), o.name, have)
      elseif isFavor then
        summary = summary .. (" That includes about %s for %d crate%s, to earn the %s %s it costs%s (you have %d).")
          :format(Money(earn.gold), earn.crateCount, plural(earn.crateCount), tostring(o.n), o.name,
            rep and (rep.favor or 0) > 0 and (" and the %d the receipts cost"):format(rep.favor) or "", have)
        if earn.short > 0 then
          summary = summary .. (" Crates for %d of that couldn't be found or priced."):format(earn.short)
        end
      else
        summary = summary .. (" Also %s %s%s."):format(tostring(o.n), o.name,
          have and (" (you have %d)"):format(have) or "")
      end
    end
    local repNotes
    if rep then
      local words
      words, repNotes = repWords(rep)
      summary = summary .. words
    end
    if unsure then summary = summary .. " Where to learn it isn't confirmed." end
    local learnGold = extraGold - (earn and earn.gold or 0) - (rep and rep.gold or 0)
    if rep then costs.parts[#costs.parts + 1] = repPart(rep) end
    if earn and earn.crateCount > 0 then
      costs.parts[#costs.parts + 1] = { ("%d crate%s for %d Merchant's Favor"):format(earn.crateCount,
        plural(earn.crateCount), earn.need), floor(earn.gold + 0.5) }
    end
    local label = count > 1 and ("Materials for %d"):format(count) or "Materials for one"
    if not e.known then
      label = (src.how == "vendor" or src.how == "ah") and "Pattern and materials" or "Learning it and materials"
    end
    if learnGold > 0.5 then costs.parts[#costs.parts + 1] = { label, floor(learnGold + 0.5) } end
    costs.total = floor(total + 0.5)
    for _, o in ipairs(others) do
      local have = o.currency and P.Currency(key, o.currency) or nil
      if o.currency == FAVOR and earn and earn.short > 0 then
        costs.notes[#costs.notes + 1] = ("Crates for %d of the %s %s couldn't be found or priced.")
          :format(earn.short, tostring(o.n), o.name)
      elseif not earn or o.currency ~= FAVOR then
        costs.notes[#costs.notes + 1] = ("Also %s %s%s."):format(tostring(o.n), o.name,
          have and (" (you have %d)"):format(have) or "")
      end
    end
    if unsure then costs.notes[#costs.notes + 1] = "Where to learn it isn't confirmed." end
    if earn then
      for _, w in ipairs(earn.warnings) do costs.notes[#costs.notes + 1] = w end
      costs.notes[#costs.notes + 1] = earn.note
    end
    for _, note in ipairs(repNotes or {}) do costs.notes[#costs.notes + 1] = note end
    t.tail, t.mats, t.summary, t.costs = steps, (#mats > 0 and mats or nil), summary, costs
  end
  t.planned = true
  settle(t, level)
  return t
end

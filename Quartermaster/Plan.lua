-- The plan window: shows a profession's goals and the plan for the goal you pick, as a
-- checklist, and ticks steps off as you do them in game. The planning itself is in the Planner
-- files; this file shows what they work out and tracks progress.
--
-- Each profession has its own goals (ns.Planner.Plans()[profession], worked out in game and
-- kept in memory). The ones showing are the open profession window's, or the last you looked at:
--   targets = { { id, name, skill, known, cost, tip = {lines}, icon, no = "why it can't be
--                 picked yet", level = <skill to reach first>, tail = {steps after that},
--                 mats, title, summary, costs, planned } }   every recipe and skill checkpoint
--   groups  = { { label, ids = {...}, flat,     how the dropdown lists them; "sections" split a
--                 sections = { { label, ids } } } }   group under headings (tiers of gear)
--   a target with made = true has already been crafted: it's greyed in the dropdown
--   levels  = { [skill] = { steps, mats } }     the steps to reach each skill level
--   items   = { [itemID] = { name, each, where } }   every material's name and cheapest price
--   a target's req = { { itemID, count }, ... } is what one craft of it takes
--   selected = the goal showing now
-- The steps shown are the selected goal's: its level's steps, then its own. A goal's plan is
-- worked out when it's picked (planned = true once it is). Each step is
--   { k = kind, title = "...", sub = "...", icon = itemID, done = true|nil, ... }
--       "collect" / "buy": done when you hold `target` of `item` (bags and bank), or, without a
--                          target, `n` more than you held when the step came up; a "collect" with
--                          `faction` and `rep` (receipts) also once that reputation is reached
--       "learn":           done when you know `spell`
--       "make":            done after `n` crafts of `spell`
--       "craft":           done when `profession` reaches `skill`
--       "sell":            done when none of `item` is left in your bags (after the step before it)
--       "currency":        done when you hold `n` of currency `cur` (Merchant's Favor)
--       "bank":            added here, first in the list, for a material the plan needs that's
--                          in your bank: done once it's in your bags (or the bank has none left)
--       a step with map, x and y has a place, for the optional waypoint; a step with
--       near = "vendor" | "mailbox" | "banker" | "auctioneer" | "crates" goes to the nearest one of those
--       from where you're standing (worked out when the arrow is set)
--
-- The window opens and closes only with the minimap button, /qm and its close button: no game
-- window ever brings it up, moves it or takes it away. Open or closed, and where you dragged it,
-- are kept between sessions. Opening a profession window shows that profession's goals in it.
-- It's built from the game's own window parts (the portrait window, scroll frame, tick box and
-- small button WoW Forever uses) and drawn in Forever's own interface art, like Bag Ledger
-- (ns.ART in Core.lua): the bank's stone, the list in a bronze-framed sheet, "Materials" and
-- "Steps" on heading bands, one card a row with its icon in a slot frame, the step you're on lit,
-- and a bar for the steps done. Rows follow the old CraftMatch panel: an icon, a title, a
-- colored detail line, and progress on the right.
-- Clicking a row does the step, as far as an addon can:
--   a crafting step  selects the recipe in the profession window, fills in how many, and starts
--   a buying step    searches the auction house for the item when it's open; otherwise points
--                    the way (a TomTom arrow) when the step has a place
--   a learning step  points the way
-- Pointing the way is there only when TomTom is installed, and only on a click: the plan
-- never sets an arrow by itself.
--   /qm   show or hide the window

local _, ns = ...

local Try = ns.Try
local GetItemCount = (C_Item and C_Item.GetItemCount) or GetItemCount
local GetItemIcon = (C_Item and C_Item.GetItemIconByID) or GetItemIcon

local window, rows = nil, {}

local GREY, WHITE, GREEN, RED, GOLD = "|cff808080", "|cffffffff", "|cff40ff40", "|cffff4040", "|cffffd100"
-- The detail line's color says what kind of step it is.
local KIND_COLOR = {
  buy = "|cffff8040", collect = "|cffff8040",   -- getting materials (orange, like "need ..." in CraftMatch)
  bank = "|cffff8040",
  learn = "|cff66bbff",                           -- a trip to a trainer
  make = GREEN, craft = GREEN,                    -- crafting
  currency = "|cffff8040",                        -- earning a currency
  fill = "|cffff8040", writ = "|cffff8040", rep = "|cffff8040",   -- crates and writs
  sell = GOLD,                                    -- gold coming back
}
local QUESTION_MARK = 134400

-- Auction prices, auction searches and the shopping list are Auctionator's: without it
-- installed, nothing in the window mentions the auction house.
local function HasAuctionator()
  return type(Auctionator) == "table"
end

local function Valid(p)
  return type(p) == "table" and type(p.targets) == "table"
end

-- Every profession's goals for this character, by profession.
local function Plans()
  if not ns.Char() then return nil end
  return ns.Planner.Plans()
end

local active -- the profession whose plan is showing

-- The names of the professions that have a plan, in order.
local function PlanNames()
  local names = {}
  for name, p in pairs(Plans() or {}) do
    if Valid(p) then names[#names + 1] = name end
  end
  table.sort(names)
  return names
end

-- The plan that's showing: the one picked, else the one you last looked at, else the first.
local function Plan()
  local plans = Plans()
  if not plans then return nil end
  if active and Valid(plans[active]) then return plans[active] end
  local c = ns.Char()
  if c.planShown and Valid(plans[c.planShown]) then
    active = c.planShown
    return plans[active]
  end
  active = PlanNames()[1]
  return active and plans[active] or nil
end

local function Target(plan, id)
  if type(plan.targets) ~= "table" or id == nil then return nil end
  -- Several goals picked together are one goal of their own.
  if id == "multi" then return plan.multi end
  for _, t in ipairs(plan.targets) do
    if t.id == id then return t end
  end
end

-- What's showing: the plan itself, or the selected goal's steps (the steps to reach its skill
-- level, then its own). Built once per selection; the step tables are the saved ones, so
-- progress is kept on them.
local views = setmetatable({}, { __mode = "k" })

local BankSteps

-- What to call a place a step goes to when it's "the nearest one of these".
local NEAR_LABEL = { vendor = "Vendor", mailbox = "Mailbox", banker = "Bank", auctioneer = "Auction house",
  crates = "Crate hand-in" }

-- Where a step sends you: map, x, y and a name for the arrow, or nil when it's nowhere in
-- particular. A step that any place of a kind will do for (near) gets the nearest one you've
-- recorded, from where you're standing now.
local function PlaceOf(step)
  if step.near and ns.P and ns.P.Nearest then
    local npc = ns.P.Nearest(ns.PlayerKey(), step.near)
    if npc and type(npc.map) == "number" and type(npc.x) == "number" and type(npc.y) == "number" then
      local name = npc.name
      if step.near == "auctioneer" or step.near == "mailbox" or not name then name = NEAR_LABEL[step.near] end
      return npc.map, npc.x, npc.y, name, npc
    end
  end
  local fixed = type(step.map) == "number" and type(step.x) == "number" and type(step.y) == "number"
  -- Something a trainer teaches: the nearest trainer known to teach it from where you are now,
  -- when that's nearer than the one the plan named when it was worked out.
  if step.teach and ns.P and ns.P.Teachers and ns.P.NearestOf and ns.P.Here then
    local ok, spot = pcall(function()
      local here = ns.P.Here()
      if not here then return nil end
      -- The nearest trainer that teaches it, opened or not (ns.P.NearestTeacher).
      local best
      if ns.P.NearestTeacher then
        best = ns.P.NearestTeacher(ns.PlayerKey(), step.prof or step.profession, step.teach)
      else
        local ids = ns.P.Teachers(ns.PlayerKey(), step.teach)
        best = #ids > 0 and ns.P.NearestOf(ns.PlayerKey(), ids) or nil
      end
      if best and fixed and not ns.P.Better(best, 0, { map = step.map, x = step.x, y = step.y }, 0, here) then return nil end
      return best
    end)
    if ok and spot and type(spot.map) == "number" and type(spot.x) == "number" and type(spot.y) == "number" then
      return spot.map, spot.x, spot.y, spot.name or step.where, spot
    end
  end
  -- A pattern a vendor sells: the nearest of its sellers (Questie's data) from where you are now,
  -- when that's nearer than the vendor the plan named.
  if step.k == "learn" and type(step.pattern) == "number" and ns.P and ns.P.NearestSeller and ns.P.Here then
    local ok, spot = pcall(function()
      local here = ns.P.Here()
      local best = here and ns.P.NearestSeller(ns.PlayerKey(), step.pattern, true) or nil
      if best and fixed and not ns.P.Better(best, 0, { map = step.map, x = step.x, y = step.y }, 0, here) then return nil end
      return best
    end)
    if ok and spot and type(spot.map) == "number" and type(spot.x) == "number" and type(spot.y) == "number" then
      return spot.map, spot.x, spot.y, spot.name or step.where, spot
    end
  end
  -- An ordinary vendor good (Copper Rod, thread, vials: every trade supplier has them, without limit):
  -- the nearest seller from where you are now, when that's nearer than the vendor the plan named
  -- when it was worked out (2026-12-11, the user, in Darnassus, sent to Stormwind for 2 Copper Rods
  -- that two Darnassus vendors sell: "im not walking all the way there ... just reroute me").
  if step.k == "buy" and type(step.item) == "number" and ns.P and ns.P.NearestSeller and ns.P.Here then
    local ok, spot = pcall(function()
      local here = ns.P.Here()
      if not here then return nil end
      local ordinary = ns.vendorGoods and ns.vendorGoods[step.item] ~= nil
      local best = ns.P.NearestSeller(ns.PlayerKey(), step.item, ordinary)
      if best and fixed and not ns.P.Better(best, 0, { map = step.map, x = step.x, y = step.y }, 0, here) then return nil end
      return best
    end)
    if ok and spot and type(spot.map) == "number" and type(spot.x) == "number" and type(spot.y) == "number" then
      local where = spot.name and (spot.zone and (spot.name .. " in " .. spot.zone) or spot.name) or step.where
      return spot.map, spot.x, spot.y, where, spot
    end
  end
  if fixed then return step.map, step.x, step.y, step.where end
end
ns.PlanPlaceOf = PlaceOf

-- "Take it from your bank" steps, first in the list: one for each material the plan needs that's
-- in your bank while your bags don't hold enough. They're kept with the goals (per goal), so a
-- step stays ticked once done even after crafting uses the materials up.
BankSteps = function(plan, v)
  local GetItemCountFn = GetItemCount
  plan.bankSteps = type(plan.bankSteps) == "table" and plan.bankSteps or {}
  local goal = tostring(plan.selected or "plan")
  local kept = plan.bankSteps[goal]
  if type(kept) ~= "table" then kept = {} end
  local out = {}
  for _, mat in ipairs(v.mats or {}) do
    local step = kept[mat.item]
    if not step and GetItemCountFn and mat.item then
      local total = Try(GetItemCountFn, mat.item, true) or 0
      local bags = Try(GetItemCountFn, mat.item, false) or 0
      local need = mat.need or 0
      local take = math.min(total, need) - bags
      if total > bags and take > 0 then
        -- Any bank will do: the arrow goes to the nearest banker you've used.
        step = { k = "bank", item = mat.item, icon = mat.item, n = take, want = math.min(total, need),
          title = "Take " .. take .. " " .. tostring(mat.name or "") .. " from your bank",
          sub = "From your bank into your bags", near = "banker" }
        kept[mat.item] = step
      end
    end
    if step then out[#out + 1] = step end
  end
  if next(kept) then plan.bankSteps[goal] = kept end
  -- The auction house stop, after the bank: everything the plan buys there, in one visit (the
  -- Shopping list). Kept per goal like the bank steps, so it stays ticked once it's bought.
  plan.auctionSteps = type(plan.auctionSteps) == "table" and plan.auctionSteps or {}
  local stop = plan.auctionSteps[goal]
  if not stop and HasAuctionator() and GetItemCountFn then
    local items, names = {}, {}
    for _, mat in ipairs(v.mats or {}) do
      if mat.where == "auction house" and mat.item then
        local have = Try(GetItemCountFn, mat.item, true) or 0
        if (mat.need or 0) > have then
          items[#items + 1] = { item = mat.item, want = mat.need }
          names[#names + 1] = (mat.need - have) .. " " .. tostring(mat.name or "")
        end
      end
    end
    if #items > 0 then
      stop = { k = "auction", items = items, icon = items[1].item, near = "auctioneer",
        title = "Buy " .. #items .. (#items == 1 and " material" or " materials") .. " at the auction house",
        sub = table.concat(names, ", ") }
      plan.auctionSteps[goal] = stop
    end
  end
  if stop then out[#out + 1] = stop end
  local byItem = {}
  for _, mat in ipairs(v.mats or {}) do byItem[mat.item] = mat end
  for _, step in ipairs(v.steps or {}) do
    -- Bad luck left this craft short: what it takes from here is bought right before it, and
    -- only now that it's needed.
    if step.k == "craft" and (step.extra or 0) > 0 and not step.done then
      -- Worked out until there's something to buy; once there is, it stays (so it ticks off).
      if not (step.extraStop and #step.extraStop > 0) and type(step.reagents) == "table" and GetItemCountFn then
        local items, names, buys = {}, {}, {}
        for _, pair in ipairs(step.reagents) do
          local mat = pair[1] and byItem[pair[1]]
          local want = (pair[2] or 1) * math.max(0, step.n + step.extra - (step.made or 0))
          local have = mat and (Try(GetItemCountFn, mat.item, true) or 0) or 0
          if mat and want > have then
            if mat.where == "auction house" or not (mat.map and mat.x) then
              items[#items + 1] = { item = mat.item, want = want }
              names[#names + 1] = (want - have) .. " " .. tostring(mat.name or "")
            else
              buys[#buys + 1] = { k = "buy", item = mat.item, icon = mat.item, n = want - have, target = want,
                title = "Bad luck: buy " .. (want - have) .. " more " .. tostring(mat.name or ""),
                sub = tostring(mat.where or "") .. ", for the extra crafts", map = mat.map, x = mat.x, y = mat.y,
                where = mat.where, near = mat.near }
            end
          end
        end
        local stops = {}
        if #items > 0 then
          stops[1] = { k = "auction", items = items, icon = items[1].item, near = "auctioneer",
            title = "Bad luck: buy " .. #items .. " more " .. (#items == 1 and "material" or "materials") .. " at the auction house",
            sub = table.concat(names, ", ") }
        end
        for _, b in ipairs(buys) do stops[#stops + 1] = b end
        step.extraStop = stops
      end
      for _, extra in ipairs(step.extraStop or {}) do out[#out + 1] = extra end
    end
    out[#out + 1] = step
  end
  return out
end
local function ViewOf(plan)
  local seen = views[plan]
  if seen and seen.selected == plan.selected then return seen end
  local v = { plan = plan, selected = plan.selected, steps = {}, mats = {} }
  local t = Target(plan, plan.selected)
  -- A goal's plan is there once it's been worked out.
  local ready = t and (t.planned or plan.fixed) and not t.no
  local level = ready and t.level and type(plan.levels) == "table" and plan.levels[t.level] or nil
  v.target = t
  local need, order = {}, {}
  if ready then
    local lead = level and type(level.steps) == "table" and level.steps or {}
    local tail = type(t.tail) == "table" and t.tail or {}
    -- One trip per vendor: the goal's own purchases join the skill plan's earlier trip there.
    if ns.Goals and ns.Goals.FoldBuys then
      plan.folds = type(plan.folds) == "table" and plan.folds or {}
      local goal = tostring(plan.selected)
      plan.folds[goal] = plan.folds[goal] or {}
      local ok, a, b = pcall(ns.Goals.FoldBuys, lead, tail, plan.folds[goal])
      if ok and type(a) == "table" and type(b) == "table" then lead, tail = a, b end
    end
    for _, list in ipairs({ lead, tail }) do
      for _, step in ipairs(list) do v.steps[#v.steps + 1] = step end
    end
    -- Fewer trips: patterns bought with the first errands, trainer recipes with an earlier stop there.
    if ns.Goals and ns.Goals.GroupStops then
      plan.stops = type(plan.stops) == "table" and plan.stops or {}
      local goal = tostring(plan.selected)
      plan.stops[goal] = plan.stops[goal] or {}
      local function placeOf(step)
        local m, x, y = PlaceOf(step)
        if m then return { map = m, x = x, y = y } end
      end
      local ok, grouped = pcall(ns.Goals.GroupStops, v.steps, plan.skill, plan.stops[goal], placeOf)
      if ok and type(grouped) == "table" then v.steps = grouped end
    end
    for _, list in ipairs({ level and level.mats or {}, t.mats or {} }) do
      for _, mat in ipairs(type(list) == "table" and list or {}) do
        if mat.item then
          if not need[mat.item] then
            need[mat.item] = { item = mat.item, name = mat.name, need = 0, each = mat.each, where = mat.where,
              also = mat.also, map = mat.map, x = mat.x, y = mat.y, near = mat.near, guess = mat.guess }
            order[#order + 1] = need[mat.item]
          end
          need[mat.item].need = need[mat.item].need + (mat.need or 0)
        end
      end
    end
  end
  -- Bad luck: the materials for the extra crafts a craft step now takes (see Luck).
  local meta = type(plan.items) == "table" and plan.items or {}
  for _, step in ipairs(v.steps) do
    if step.k == "craft" and (step.extra or 0) > 0 and type(step.reagents) == "table" then
      for _, pair in ipairs(step.reagents) do
        local item = pair[1]
        if item then
          if not need[item] then
            local m = meta[item] or {}
            need[item] = { item = item, name = m.name or ("item " .. item), need = 0, each = m.each, where = m.where,
              map = m.map, x = m.x, y = m.y, near = m.near }
            order[#order + 1] = need[item]
          end
          need[item].need = need[item].need + step.extra * (pair[2] or 1)
        end
      end
    end
  end
  -- What the plan's crafts have used up since it was worked out is no longer needed.
  local used = type(plan.usedMats) == "table" and plan.usedMats[tostring(plan.selected)] or nil
  if used then
    for _, mat in ipairs(order) do mat.need = math.max(0, mat.need - (used[mat.item] or 0)) end
  end
  table.sort(order, function(a, b) return tostring(a.name) < tostring(b.name) end)
  v.mats = order
  v.ready = ready and true or false
  v.title = t and (t.title or t.name) or plan.title
  if not t then
    v.summary = plan.summary
  elseif ready then
    v.summary = t.summary
  else
    v.summary = t.no or "Working out the cheapest plan..."
  end
  v.steps = BankSteps(plan, v)
  views[plan] = v
  return v
end

-- Professions whose Refresh button was pressed and whose goals aren't back yet.
local refreshing = {}

-- Forgets the built views, so the next look rebuilds them (after the bank changes).
local function ForgetViews()
  for plan in pairs(views) do views[plan] = nil end
end
ns.PlanForgetViews = ForgetViews

local function View()
  local plan = Plan()
  return plan and ViewOf(plan) or nil
end

-- True while the goal showing has a worked-out plan with a step still to do.
local function InProgress(profession)
  profession = profession or active
  local plan = profession and Plans() and Plans()[profession]
  if not plan or plan.stub or not plan.selected then return false end
  local ok, v = pcall(ViewOf, plan)
  if not ok or not (v and v.ready) then return false end
  for _, step in ipairs(v.steps or {}) do
    if not step.done then return true end
  end
  return false
end

-- 12345 -> "1g 23s 45c"
local function Money(copper)
  copper = math.floor((copper or 0) + 0.5)
  local g, sv, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
  local parts = {}
  if g > 0 then parts[#parts + 1] = g .. "g" end
  if sv > 0 then parts[#parts + 1] = sv .. "s" end
  if c > 0 or #parts == 0 then parts[#parts + 1] = c .. "c" end
  return table.concat(parts, " ")
end

local function Count(item, withBank)
  if not (item and GetItemCount) then return 0 end
  return Try(GetItemCount, item, withBank and true or false) or 0
end

-- What the plan still has to spend, from now: the materials you're still short (as the table
-- counts them) and the fees of learn steps not done yet. Gold already spent on the plan isn't in
-- it, so buying the materials doesn't make you "short".
local function StillToSpend(v)
  local left = 0
  for _, mat in ipairs(v and v.mats or {}) do
    local short = math.max(0, (mat.need or 0) - Count(mat.item, true))
    if short > 0 and mat.each then left = left + short * mat.each end
  end
  for _, step in ipairs(v and v.steps or {}) do
    if (step.k == "learn" or step.k == "rank") and not step.done and type(step.cost) == "number" then left = left + step.cost end
  end
  return math.floor(left + 0.5)
end

-- The cost line under the dropdowns: what the goal still costs, going down as you get its
-- materials and learn its recipes (the user, 2026-11-24: "as i acquire items, this cost should go
-- down"), against the gold you have right now (green when it covers it). What the whole plan
-- costs, and what that's made of, is in its tooltip.
local function CostParts(v)
  local costs = v and v.ready and v.target and type(v.target.costs) == "table" and v.target.costs or nil
  if not costs then return nil end
  local left = StillToSpend(v)
  local have = Try(GetMoney) or 0
  local out = { caption = "Cost", big = "|cffffffff" .. Money(left) .. "|r",
    have = (have >= left and "|cff40ff40" or "|cffff4040") .. Money(have) .. "|r", net = left }
  -- The same in one line (what the header read before the panel).
  out.line = "Cost " .. out.big .. "   You have " .. out.have
  -- A recipe no gold gets (a pattern that only drops and binds when picked up) is said beside
  -- the cost, so the figure doesn't read as everything the goal takes.
  for _, step in ipairs(v.steps or {}) do
    if step.k == "learn" and step.noBuy and not step.done then out.big = out.big .. "  |cffff8040+ recipe (drop only)|r" end
  end
  -- What's made is sold (to a vendor, or disenchanted and sold at the auction house): the net
  -- is the figure that matters (the user, 2026-12-04: "make the net cost the primary metric
  -- shown"): what's still to spend less what still comes back for the sell steps not done.
  if type(costs.back) == "number" then
    local back, any = 0, false
    for _, step in ipairs(v.steps or {}) do
      if step.k == "sell" and type(step.back) == "number" then
        any = true
        if not step.done then back = back + step.back end
      end
    end
    if not any then back = costs.back end
    local net = left - back
    out.net = net
    -- To the silver from a gold up, so the two fit beside the caption.
    local function short(c) return Money(c >= 10000 and math.floor(c / 100 + 0.5) * 100 or c) end
    out.caption = (net >= 0 and "Net cost" or "Net gain")
      .. GREY .. "   spend |r|cffffffff" .. short(left) .. "|r" .. GREY .. "  ·  back |r|cffffffff" .. short(back) .. "|r"
    out.big = net >= 0 and ("|cffffffff" .. Money(net) .. "|r") or ("|cff40ff40+" .. Money(-net) .. "|r")
  end
  return out
end

-- How much gold the plan is short of what it still has to spend, for the line under the
-- materials' total: "37s 66c short". Nil when you have enough.
local function ShortText(v)
  local costs = v and v.ready and v.target and type(v.target.costs) == "table" and v.target.costs or nil
  if not costs then return nil end
  local left = StillToSpend(v)
  local have = Try(GetMoney) or 0
  if have >= left then return nil end
  return "|cffff4040" .. Money(left - have) .. " short|r"
end

local function CostTooltip(self)
  local v = View()
  local costs = v and v.ready and v.target and type(v.target.costs) == "table" and v.target.costs or nil
  if not costs then return end
  GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
  GameTooltip:AddLine("What " .. tostring(v.target.name) .. " costs")
  for _, part in ipairs(type(costs.parts) == "table" and costs.parts or {}) do
    GameTooltip:AddDoubleLine(tostring(part[1]), Money(part[2]), 1, 1, 1, 1, 1, 1)
  end
  GameTooltip:AddDoubleLine("Total", Money(costs.total or 0), 1, 0.82, 0, 1, 0.82, 0)
  if type(costs.back) == "number" then
    local after = (costs.total or 0) - costs.back
    GameTooltip:AddDoubleLine(ns.P.Crafts() == "disenchant" and "Disenchanting or selling what you make" or "Selling what you make to a vendor", "-" .. Money(costs.back), 0.25, 1, 0.25, 0.25, 1, 0.25)
    GameTooltip:AddDoubleLine(after >= 0 and "After selling" or "Ahead after selling", Money(math.abs(after)),
      1, 0.82, 0, 1, 0.82, 0)
  end
  GameTooltip:AddDoubleLine("Still to spend", Money(StillToSpend(v)), 1, 0.82, 0, 1, 1, 1)
  GameTooltip:AddDoubleLine("You have", Money(Try(GetMoney) or 0), 0.7, 0.7, 0.7, 1, 1, 1)
  for _, note in ipairs(type(costs.notes) == "table" and costs.notes or {}) do
    GameTooltip:AddLine(note, 0.7, 0.7, 0.7, true)
  end
  if not HasAuctionator() then
    GameTooltip:AddLine("No Auctionator data: this counts vendor and trainer prices only.", 1, 0.5, 0.25, true)
  end
  GameTooltip:Show()
end

-- "3/10" in red or green, and how much of what you have is in the bank rather than your bags.
local function HaveText(item, need)
  local total = Count(item, true)
  local inBank = math.max(0, total - Count(item, false))
  local text = (total >= need and "|cff40ff40" or "|cffff4040") .. total .. "/" .. need .. "|r"
  if inBank > 0 then text = text .. " |cff9d9d9d(" .. inBank .. " in bank)|r" end
  return text, total
end

-- How many of a recipe the materials you hold right now would make (bags and bank together).
-- Nil when the recipe's materials aren't known.
local function CanMake(t)
  if type(t.req) ~= "table" or #t.req == 0 then return nil end
  local most
  for _, pair in ipairs(t.req) do
    local n = math.floor(Count(pair[1], true) / math.max(1, pair[2] or 1))
    if not most or n < most then most = n end
  end
  return most
end

-- What the materials for one craft still cost: the part of each you don't hold (bags and bank), at
-- the plan's price for it. Returns copper and whether some of it has no price; nil when the
-- recipe's materials aren't known.
local function MatsCost(t, plan)
  if type(t.req) ~= "table" or #t.req == 0 then return nil end
  local info = plan and type(plan.items) == "table" and plan.items or {}
  local total, unpriced = 0, false
  for _, pair in ipairs(t.req) do
    local short = math.max(0, (pair[2] or 1) - Count(pair[1], true))
    if short > 0 then
      local each = info[pair[1]] and info[pair[1]].each
      if each then total = total + short * each else unpriced = true end
    end
  end
  return total, unpriced
end
ns.PlanMatsCost = MatsCost

-- The first step that isn't done yet.
local function CurrentStep(v)
  for i, step in ipairs(v.steps) do
    if not step.done then return i, step end
  end
end

----------------------------------------------------------------------
-- Progress
----------------------------------------------------------------------

-- How far along a step is, as (have, need), for the kinds that count something.
local function Progress(step)
  local k = step.k
  if k == "buy" or k == "collect" then
    local have = Count(step.item, true)
    if step.target then return have, step.target end
    if step.base and step.n then return math.max(0, have - step.base), step.n end
    return nil, step.n
  elseif k == "currency" then
    local info = step.cur and C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo
      and Try(C_CurrencyInfo.GetCurrencyInfo, step.cur)
    return info and info.quantity or nil, step.n
  elseif k == "writ" or k == "rep" then
    -- Reputation earned with the faction, against where the step should bring it.
    return step.faction and ns.Reputation and ns.Reputation(step.faction) or nil, step.n
  elseif k == "bank" then
    return Count(step.item, false), step.want or step.n
  elseif k == "auction" then
    -- How many of its materials you now hold enough of.
    local have = 0
    for _, it in ipairs(step.items or {}) do
      if Count(it.item, true) >= (it.want or 0) then have = have + 1 end
    end
    return have, #(step.items or {})
  elseif k == "make" then
    return step.made or 0, step.n or 1
  elseif k == "craft" then
    return ns.profSkill and step.profession and ns.profSkill[step.profession] or nil, step.skill
  end
end

----------------------------------------------------------------------
-- Bad luck with skill-ups
----------------------------------------------------------------------
-- The plan's craft counts are what the odds expect. When a craft step's crafts are all made and
-- the skill is still short, the plan carries on to the next recipe if it can be made at the skill
-- you have (lower skill makes it more likely to give points, so it makes them up). Only when
-- nothing can carry on (the last recipe, or the next one needs more skill) is anything more bought:
-- a "buy more" step right before that craft, for the crafts it now takes from where you are.

local function SkillOf(step)
  return ns.profSkill and step.profession and ns.profSkill[step.profession] or nil
end

-- Crafts a step's recipe is expected to take from `skill` to the step's skill; nil when it would
-- go grey on the way.
local function CraftsFor(step, skill)
  local d = step.diff
  if type(d) ~= "table" or not (ns.P and ns.P.Chance) then return nil end
  local n = 0
  for s = skill, step.skill - 1 do
    local p = ns.P.Chance(s, d)
    if p <= 0 then return nil end
    n = n + 1 / p
  end
  return math.max(1, math.ceil(n - 1e-6))
end

-- Works out what bad luck means for each craft step whose crafts are all made: carry on, buy more,
-- or (the recipe gives no more points) Refresh. Returns true when anything changed.
local function Luck(v)
  local changed = false
  for i, step in ipairs(v.steps) do
    if step.k == "craft" and not step.done and step.n and step.skill and step.diff then
      local skill = SkillOf(step)
      if skill and skill < step.skill and (step.made or 0) >= step.n + (step.extra or 0) then
        local nextCraft
        for j = i + 1, #v.steps do
          local s = v.steps[j]
          if s.k == "craft" and not s.done and s.profession == step.profession then
            nextCraft = s
            break
          end
        end
        if nextCraft and nextCraft.spell ~= step.spell and type(nextCraft.diff) == "table"
          and skill >= (nextCraft.diff[1] or math.huge) then
          step.carried = skill
          changed = true
        else
          local more = CraftsFor(step, skill)
          if more then
            step.extra, step.extraStop, step.stuck = (step.extra or 0) + more, nil, nil
            step.extraAt = skill
          else
            step.stuck = skill
          end
          changed = true
        end
      end
    end
  end
  return changed
end

-- A step that needs a Refresh: bad luck and its recipe gives no more points.
local function Behind(step)
  return step.k == "craft" and not step.done and step.stuck ~= nil
end

local function IsDone(v, i, step)
  local k = step.k
  if k == "bank" then
    -- In your bags, or nothing of it left in the bank to take.
    local bags, total = Count(step.item, false), Count(step.item, true)
    return bags >= (step.want or step.n or 0) or total <= bags
  elseif k == "craft" and step.carried then
    -- Bad luck, but the next recipe carries on from here.
    return true
  elseif k == "buy" and step.learns and (Try(IsPlayerSpell, step.learns) or (step.item and Count(step.item, true) >= 1)) then
    -- A pattern bought to learn: done once it's held or learned.
    return true
  elseif k == "buy" or k == "collect" or k == "make" or k == "craft" or k == "currency" or k == "auction" or k == "writ" or k == "rep" then
    -- Something got for reputation's sake (receipts) is also done once the reputation is there.
    if k == "collect" and step.rep and step.faction and ns.Reputation then
      local earned = ns.Reputation(step.faction)
      if earned and earned >= step.rep then return true end
    end
    local have, need = Progress(step)
    return have ~= nil and need ~= nil and have >= need
  elseif k == "fill" then
    -- Filled once the empty crates have gone (a filled one is another item), or that much of
    -- the material has gone, counted from the most you've held (CheckSteps keeps count); or,
    -- failing both, once the Favor it was for is there.
    if step.crate and step.cratePeak and step.crateDrop and Count(step.crate, true) <= step.cratePeak - step.crateDrop then
      return true
    end
    if step.item and step.peak and step.drop and step.drop > 0 and Count(step.item, true) <= step.peak - step.drop then
      return true
    end
    local info = step.cur and C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo
      and Try(C_CurrencyInfo.GetCurrencyInfo, step.cur)
    return info ~= nil and step.favor ~= nil and (info.quantity or 0) >= step.favor
  elseif k == "station" then
    -- Placed once the one you held is gone, or once the craft it's for (the next step) is done.
    if step.item and (step.peak or 0) >= 1 and Count(step.item, true) < step.peak then return true end
    local after = v.steps[i + 1]
    return after ~= nil and (after.k == "make" or after.k == "craft") and after.done == true
  elseif k == "learn" then
    return step.spell ~= nil and Try(IsPlayerSpell, step.spell) and true or false
  elseif k == "rank" then
    -- Trained once the profession's cap is past where it was.
    local cap = ns.profMax and step.profession and ns.profMax[step.profession]
    return cap ~= nil and step.cap ~= nil and cap > step.cap
  elseif k == "sell" then
    local before = v.steps[i - 1]
    return step.item ~= nil and (before == nil or before.done) and step.had and Count(step.item, false) == 0
  end
  return false
end

local Refresh

-- Ticks off every step that's now finished. A step you ticked or unticked by hand is left alone.
local function CheckSteps(v)
  local changed = Luck(v)
  -- Extra crafts with nothing to buy yet: looked at again as the bags change.
  for _, step in ipairs(v.steps) do
    if step.k == "craft" and (step.extra or 0) > 0 and not step.done and not (step.extraStop and #step.extraStop > 0) then
      views[v.plan] = nil
    end
  end
  if changed then views[v.plan] = nil end
  -- Buying steps without a fixed target count from what you hold when they come up. A run of
  -- them in a row starts counting together, since you'll buy them in one trip.
  local first = CurrentStep(v)
  for i = first or (#v.steps + 1), #v.steps do
    local step = v.steps[i]
    if step.k ~= "buy" and step.k ~= "collect" and step.k ~= "learn" then break end
    if (step.k == "buy" or step.k == "collect") and not step.done and not step.target and not step.base and step.item then
      step.base = Count(step.item, true)
      changed = true
    end
  end
  -- Crate fills: remember the most empty crates and the most of the material you've held, so
  -- what you buy for them after the plan came up doesn't hide what filling them used. Fills
  -- that share a crate or a material count on from one another, in order.
  local crateSum, matSum = {}, {}
  for _, step in ipairs(v.steps) do
    if step.k == "station" and not step.done and step.item then
      step.peak = math.max(step.peak or 0, Count(step.item, true))
    end
    if step.k == "fill" and not step.done then
      if step.crate then
        step.cratePeak = math.max(step.cratePeak or 0, Count(step.crate, true))
        crateSum[step.crate] = (crateSum[step.crate] or 0) + (step.crates or 1)
        step.crateDrop = crateSum[step.crate]
      end
      if step.item then
        step.peak = math.max(step.peak or 0, Count(step.item, true))
        matSum[step.item] = (matSum[step.item] or 0) + (step.n or 0)
        step.drop = matSum[step.item]
      end
    end
  end
  for i, step in ipairs(v.steps) do
    -- A "sell" step can only finish once you've actually had the items.
    if step.k == "sell" and not step.had and step.item and Count(step.item, false) > 0 then
      step.had = true
      changed = true
    end
    if not step.done and step.byHand == nil and IsDone(v, i, step) then
      step.done = true
      changed = true
    end
  end
  return changed
end

-- Ticks off every step that's now finished, in every profession's plan (so nothing is missed
-- on the ones that aren't showing). A step you ticked or unticked by hand is left alone.
local function Check()
  local plans = Plans()
  if not plans or not next(plans) then return end
  if ns.SaveSkills then ns.SaveSkills() end
  for _, plan in pairs(plans) do
    if Valid(plan) then CheckSteps(ViewOf(plan)) end
  end
  Refresh()
end
ns.PlanCheck = Check
-- The plan showing, as the window lays it out (for the tests).
function ns.PlanView() return View() end

function ns.PlanToggleStep(i)
  local v = View()
  local step = v and v.steps[i]
  if not step then return end
  step.done = (not step.done) and true or nil
  step.byHand = step.done and true or false
  Refresh()
end

-- A craft of a recipe counts toward the first unfinished "make" step for it.
local function OnCraft(_, unit, _, spellID)
  if unit ~= "player" or not ns.Plain(spellID) then return end
  local plans = Plans()
  if not plans or not next(plans) then return end
  for _, plan in pairs(plans) do
    if Valid(plan) then
      -- Crafting a recipe marks it as made in the dropdown straight away.
      local crafted = Target(plan, "recipe:" .. tostring(spellID))
      if crafted and not crafted.made then crafted.made = true end
      local counted, planned = false, false
      for _, step in ipairs(ViewOf(plan).steps) do
        if step.spell == spellID and not step.done and (step.k == "make" or step.k == "craft") then
          planned = true
          if not counted then
            step.made = (step.made or 0) + 1
            counted = true
          end
        end
      end
      -- A craft the plan asked for used its materials up: the plan needs that much less of
      -- them now. (The materials list would otherwise ask for them all over again.)
      if planned and crafted and type(crafted.req) == "table" then
        local goal = tostring(plan.selected)
        plan.usedMats = type(plan.usedMats) == "table" and plan.usedMats or {}
        local used = plan.usedMats[goal] or {}
        plan.usedMats[goal] = used
        for _, pair in ipairs(crafted.req) do
          if pair[1] then used[pair[1]] = (used[pair[1]] or 0) + (pair[2] or 1) end
        end
        views[plan] = nil
      end
    end
  end
  ns.Later("planCheck", 1, Check)
end

-- For the minimap button's tooltip: the plan's title, steps done and steps in all.
function ns.PlanStatus()
  local v = View()
  if not v then return nil end
  local done = 0
  for _, step in ipairs(v.steps) do
    if step.done then done = done + 1 end
  end
  return v.title or "Plan", done, #v.steps
end

----------------------------------------------------------------------
-- Pointing the way: an arrow to a step's place, set only when you click the step
----------------------------------------------------------------------

local function HasTomTom()
  return type(TomTom) == "table" and type(TomTom.AddWaypoint) == "function"
end

-- Arrows are TomTom's: without TomTom installed there are none, and nothing in the window
-- offers them (no "click to point the way").
-- Each is a route: one stop, or several when flying is quicker (the nearest flight
-- master first, then the place itself). TomTom shows one stop at a time; when you reach it, the
-- arrow moves on to the next. There is one, "click": the one a click on a row sets.
local arrows = {} -- name -> { stops, leg, uid }

-- A click takes TomTom's arrow. What the arrow pointed at before (a waypoint of yours, or
-- another addon's) gets it back when the route ends.
local arrowTarget, prior

function ns.PlanArrowTarget(uid)
  arrowTarget = uid
end

local function GiveBack()
  local was = prior
  prior = nil
  if not (type(was) == "table" and HasTomTom() and TomTom.SetCrazyArrow and TomTom.IsValidWaypoint) then return end
  local ok, valid = pcall(TomTom.IsValidWaypoint, TomTom, was)
  if ok and valid then pcall(TomTom.SetCrazyArrow, TomTom, was, was.arrivaldistance, was.title) end
end

local function ShowStop(arrow)
  local stop = arrow.stops[arrow.leg]
  if HasTomTom() then
    local ok, uid = pcall(TomTom.AddWaypoint, TomTom, stop.map, stop.x / 100, stop.y / 100, {
      title = stop.title or "Quartermaster", from = "Quartermaster", persistent = false, crazy = true,
    })
    arrow.uid = ok and uid or nil
  end
end

local function ClearArrow(name)
  local arrow = arrows[name]
  arrows[name] = nil
  if arrow and arrow.uid and HasTomTom() and TomTom.RemoveWaypoint then
    pcall(TomTom.RemoveWaypoint, TomTom, arrow.uid)
  end
end

-- The way to a place from where you stand: its stops, in order.
local function RouteTo(map, x, y, name)
  local dest = { map = map, x = x, y = y, name = name }
  if ns.P and ns.P.Route then
    local ok, stops = pcall(ns.P.Route, ns.PlayerKey(), dest)
    if ok and type(stops) == "table" and #stops > 0 then return stops end
  end
  return { { map = map, x = x, y = y, title = name } }
end

-- "Dungar Longdrink: fly to Lakeshire, then on to Kalsey Sanden"
local function RouteText(stops)
  local parts = {}
  for i, stop in ipairs(stops) do
    parts[#parts + 1] = (i > 1 and "then on to " or "") .. tostring(stop.title or "the next stop")
  end
  return table.concat(parts, ", ")
end

local function StartArrow(name, stops)
  -- Remember whose arrow this takes (a second click keeps what the first one remembered).
  if type(arrowTarget) ~= "table" then
    prior = nil
  elseif arrowTarget.from ~= "Quartermaster" then
    prior = arrowTarget
  end
  ClearArrow(name)
  local arrow = { stops = stops, leg = 1 }
  arrows[name] = arrow
  ShowStop(arrow)
  return arrow
end

-- TomTom took an arrow away (you arrived, or removed it). On a route with more stops the arrow
-- moves on to the next; at the end, the arrow goes back to what it pointed at before.
function ns.PlanWaypointRemoved(uid)
  if uid == nil then return end
  for name, arrow in pairs(arrows) do
    if arrow.uid == uid then
      arrow.uid = nil
      if arrow.leg < #arrow.stops then
        local reached = arrow.stops[arrow.leg]
        arrow.leg = arrow.leg + 1
        ShowStop(arrow)
        if reached.fly then
          ns.Print("take the flight to " .. tostring(reached.fly) .. ". The arrow now points at "
            .. tostring(arrow.stops[arrow.leg].title or "your stop") .. ".")
        end
      else
        arrows[name] = nil
        GiveBack()
      end
      return
    end
  end
end

----------------------------------------------------------------------
-- Which profession's plan is showing
----------------------------------------------------------------------

-- Switches to a profession's plan. Returns false if it has none.
local function SetActive(name)
  local plans = Plans()
  if not (plans and name and Valid(plans[name])) then return false end
  if active ~= name then
    active = name
  end
  local c = ns.Char()
  if c.planShown ~= name then
    c.planShown = name
    ns.MarkDirty("plan")
  end
  return true
end

-- Asks for the goals showing to be worked out, or brought up to date. A plan you're part-way
-- through is kept as it is (keep): buying its materials must not send it down another route.
-- Only Refresh or picking a goal works it out again.
local function Want(fresh)
  if active then ns.Planner.Want(active, not fresh and InProgress() or false) end
end

-- The game recorded something new for a profession (its first exact recipe list): its goals are
-- worked out again, unless the picked goal's plan is under way.
function ns.PlanOutdated(profession)
  ns.Planner.Want(profession, InProgress(profession))
end

function ns.PlanShowProfession(name)
  if not SetActive(name) then return false end
  Want()
  ns.PlanCheck()
  return true
end

----------------------------------------------------------------------
-- Goals: the dropdown at the top of the window
----------------------------------------------------------------------

-- For a recipe you know, the skill number takes the color the recipe has in the profession
-- window (orange, yellow, green, grey).
local DIFF_COLOR = { [0] = "|cffff8040", [1] = "|cffffff00", [2] = "|cff40c040", [3] = "|cff808080" }
-- Names take the crafted item's quality color: grey, white, green, blue, purple, orange.
local QUALITY_HEX = { [0] = "9d9d9d", [1] = "ffffff", [2] = "1eff00", [3] = "0070dd", [4] = "a335ee",
  [5] = "ff8000", [6] = "e6cc80", [7] = "00ccff" }

local function QualityColor(t)
  local q = t.q
  if q == nil and t.icon and C_Item and C_Item.GetItemQualityByID then q = Try(C_Item.GetItemQualityByID, t.icon) end
  -- The game's own color table first, so it follows the client (and its colorblind setting).
  local color = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
  if type(color) == "table" and type(color.hex) == "string" and color.hex:find("^|c") then return color.hex end
  return "|cff" .. (QUALITY_HEX[q or 1] or "ffffff")
end
-- A group's color says what kind of source it is.
local GROUP_COLOR = {
  upgrade = "|cff40ff40", known = WHITE, trainer = "|cff66bbff", vendor = GOLD, currency = "|cffff8040", ah = "|cffe6cc80",
  quest = "|cffffff00", drop = "|cffa335ee", auto = WHITE, unknown = GREY,
}

-- A recipe's own icon, for recipes that make no item (enchants).
local function SpellIcon(spell)
  if not spell then return nil end
  local texture = (C_Spell and C_Spell.GetSpellTexture and Try(C_Spell.GetSpellTexture, spell))
    or (GetSpellTexture and Try(GetSpellTexture, spell))
  if not texture and C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo then
    local info = Try(C_TradeSkillUI.GetRecipeInfo, spell)
    texture = info and info.icon
  end
  return ns.Plain(texture) and texture or nil
end

-- The icon of a step or a goal: its item's, else its recipe's.
local function IconOf(t)
  local spell = t.spell or (type(t.id) == "string" and tonumber(t.id:match("^recipe:(%d+)$"))) or nil
  return (t.icon and Try(GetItemIcon, t.icon)) or (t.item and Try(GetItemIcon, t.item)) or SpellIcon(spell)
    or (t.k == "rank" and [[Interface\Icons\INV_Misc_Book_09]]) or nil
end

local function IconText(item, t)
  local texture = (item and Try(GetItemIcon, item)) or (t and IconOf(t))
  return texture and ("|T" .. texture .. ":16:16:0:0|t ") or ""
end

-- Whether you can pay for a recipe right now: true, false, or nil when its cost isn't a number.
local function CanAfford(t)
  if not t.gold and not t.cur then return nil end
  if t.gold and (Try(GetMoney) or 0) < t.gold then return false end
  if t.cur then
    local info = C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo and Try(C_CurrencyInfo.GetCurrencyInfo, t.cur)
    if ((info and info.quantity) or 0) < (t.curN or 0) then return false end
  end
  return true
end

-- One line of the dropdown: icon, the skill needed, the name in its item quality color and, for
-- a recipe you don't know, its cost in whatever it's paid in (white if you can pay it now, red
-- if not). In a list, a recipe you know also says how many you could make right now.
-- The pieces of a line: a grey word saying what a figure is, the figure in white (red when your gold
-- doesn't cover it), a grey dot between pieces. The user, 2026-12-06, of lines that were green from end
-- to end: "it all kinda bleeds together".
local LABEL = "|cff9d9d9d"
local SEP = "  " .. LABEL .. "·|r  "
local COIN = { g = "|cffffd100", s = "|cffc7c7cf", c = "|cffeda55f" }

-- "1g 83s 84c" with the numbers in white and each coin's letter in its own color; all red when short.
local function Coins(copper, short)
  local text = Money(copper)
  if short then return RED .. text .. "|r" end
  return (text:gsub("(%d+)([gsc])", function(n, coin) return WHITE .. n .. "|r" .. COIN[coin] .. coin .. "|r" end))
end

local function GoalLabel(t, plan, inList, pct)
  if t.kind == "skill" or t.kind == "multi" then return GOLD .. tostring(t.name) .. "|r" end
  local ready = ""
  if inList and (t.known or t.made) then
    local n = CanMake(t)
    if n and n > 0 then ready = SEP .. GREEN .. "can make " .. n .. "|r" end
  end
  local money = Try(GetMoney) or 0
  -- In a list, what the materials for one still cost (the user, 2026-12-06: "i also want cost of
  -- materials to be listed on these rows, as well as recipe stuff"): the part not held, red when
  -- your gold doesn't cover it. A recipe you know that you can make now says "can make" instead.
  local mats = ""
  if inList and not t.made and ready == "" then
    local cost, unpriced = MatsCost(t, plan)
    if cost and cost > 0 then
      mats = SEP .. LABEL .. "mats|r " .. Coins(cost, money < cost)
        .. ((unpriced and HasAuctionator()) and (WHITE .. " +|r") or "")
    elseif cost and unpriced then
      if HasAuctionator() then mats = SEP .. LABEL .. "mats no price|r" end
    elseif cost then
      mats = SEP .. LABEL .. "mats|r " .. GREEN .. "held|r"
    end
  end
  local have = plan and plan.profession and ns.profSkill and ns.profSkill[plan.profession]
  -- Already crafted: the whole line is grey.
  if t.made then
    return IconText(t.icon, t) .. GREY .. (t.skill and (t.skill .. "  ") or "") .. tostring(t.name) .. "   made|r" .. ready
  end
  local name = QualityColor(t) .. tostring(t.name) .. "|r"
  -- In the upgrades list: how many percent better than what's worn (the user, same day: "can it list
  -- the % upgrade too").
  if type(pct) == "number" then name = name .. "  " .. GOLD .. ("%+d%%"):format(pct) .. "|r" end
  local skill = ""
  if t.skill then
    local color = (have and t.skill > have) and RED or WHITE
    if t.known then color = DIFF_COLOR[t.diff] or WHITE end
    skill = color .. t.skill .. "|r  "
  end
  if t.known then return IconText(t.icon, t) .. skill .. name .. ready .. mats end
  -- What's shown is what the recipe itself costs to get ("recipe 20s"), until the goal has been
  -- worked out: then it's what the whole plan costs (the user, 2026-11-24, at "Dusky Bracers 20s"
  -- over a 2g plan: "why does it say 20silver").
  local cost = ""
  local total = type(t.costs) == "table" and tonumber(t.costs.total) or nil
  if total and total > 0 then
    -- A goal worked out shows the whole plan's cost, which has the materials in it.
    mats = ""
    cost = SEP .. LABEL .. "plan|r " .. Coins(total, money < total)
  elseif t.cost and t.cost ~= "" then
    cost = SEP .. LABEL .. "recipe|r " .. (CanAfford(t) == false and RED or WHITE) .. t.cost .. "|r"
  end
  return IconText(t.icon, t) .. skill .. name .. mats .. cost
end

-- Selects a recipe in the profession window, when that window is open on the same profession.
-- (With another profession's window open it's left alone: selecting there would switch it.)
local function SelectInProfessionWindow(plan, id)
  local spell = tonumber(tostring(id):match("^recipe:(%d+)$") or "")
  local host = _G.ProfessionsFrame or _G.TradeSkillFrame
  if not (spell and host and host.IsShown and host:IsShown()) then return false end
  if not (plan.profession and ns.PlanOpenProfession and ns.PlanOpenProfession() == plan.profession) then return false end
  local T = C_TradeSkillUI
  local page = type(host.CraftingPage) == "table" and host.CraftingPage or nil
  local list = page and type(page.RecipeList) == "table" and page.RecipeList or nil
  local info = T and T.GetRecipeInfo and Try(T.GetRecipeInfo, spell)
  if list and type(list.SelectRecipe) == "function" and info and pcall(list.SelectRecipe, list, info, true) then
    return true
  end
  if T and T.OpenRecipe then return (pcall(T.OpenRecipe, spell)) end
  return false
end

-- Whether a goal is one of those picked (the one showing, or one of several).
local function IsPicked(plan, id)
  if plan.selected == id then return true end
  if plan.selected == "multi" and plan.multi then
    for _, picked in ipairs(plan.multi.ids) do
      if picked == id then return true end
    end
  end
  return false
end

-- The goals picked, in the order of their dropdowns.
local function PickedIds(plan)
  if plan.selected == "multi" and plan.multi then
    local ids = {}
    for i, id in ipairs(plan.multi.ids) do ids[i] = id end
    return ids
  end
  return plan.selected and { plan.selected } or {}
end

-- Sets the goals picked: one is an ordinary goal; two or more are planned together as one.
local function SetPicked(plan, ids)
  local prefs = plan.profession and ns.Planner.Prefs(plan.profession) or {}
  if #ids == 1 then
    plan.multi, plan.picked, plan.selected = nil, nil, ids[1]
    prefs.picked, prefs.selected = nil, ids[1]
  else
    plan.multi = ns.Goals.NewMulti(plan, ids)
    plan.picked, plan.selected = plan.multi.ids, "multi"
    prefs.picked, prefs.selected = plan.multi.ids, "multi"
  end
  ns.MarkDirty("plan")
  ForgetViews()
  -- The plan is worked out now, from what you have at this moment.
  if active then ns.Planner.Want(active) end
  ns.PlanCheck()
end

-- How many goals can be picked together (one dropdown each).
local MAX_GOALS = 5

-- Puts a goal in one of the goal dropdowns: index 1 is the first, and the next index after the
-- last picked goal adds another. With no id, that dropdown's goal is taken out. Returns true if
-- anything changed.
function ns.PlanPick(index, id)
  local plan = Plan()
  if not plan or plan.fixed and index ~= 1 then return false end
  local ids = PickedIds(plan)
  if id == nil then
    if #ids <= 1 or not ids[index] then return false end -- the last goal stays
    table.remove(ids, index)
  else
    local t = Target(plan, id)
    if not t or t.no or id == "multi" or index < 1 or index > math.min(#ids + 1, MAX_GOALS) then return false end
    for i, picked in ipairs(ids) do
      if picked == id and i ~= index then return false end -- already in another dropdown
    end
    ids[index] = id
  end
  -- The goals picked already: nothing changes, and a plan under way stays as it is.
  local before = PickedIds(plan)
  if #before == #ids then
    local same = true
    for i, picked in ipairs(ids) do
      if before[i] ~= picked then same = false end
    end
    if same then return true end
  end
  if plan.fixed then
    -- Ready-made goals can't be combined: just the one.
    return ns.PlanSelect(ids[1])
  end
  if id and #ids == 1 then SelectInProfessionWindow(plan, id) end
  SetPicked(plan, ids)
  return true
end

-- How many of the recipe goal in a dropdown to craft. Nil when that dropdown's goal isn't a recipe.
function ns.PlanCount(index)
  local plan = Plan()
  local id = plan and PickedIds(plan)[index]
  local t = id and Target(plan, id)
  if not t or t.kind == "skill" or plan.fixed then return nil end
  return ns.Goals.Count(plan, id)
end

-- Sets how many of the recipe goal in a dropdown to craft (the count box beside it), and works
-- its plan out again for that many. Returns true if anything changed.
function ns.PlanSetCount(index, n)
  local plan = Plan()
  local id = plan and PickedIds(plan)[index]
  local t = id and Target(plan, id)
  n = tonumber(n)
  if not t or t.kind == "skill" or plan.fixed or not n then return false end
  n = math.max(1, math.min(ns.Goals.MAX_COUNT, math.floor(n)))
  if n == ns.Goals.Count(plan, id) then return false end
  local prefs = plan.profession and ns.Planner.Prefs(plan.profession) or {}
  prefs.counts = type(prefs.counts) == "table" and prefs.counts or {}
  prefs.counts[tostring(id)] = n > 1 and n or nil
  plan.counts = prefs.counts
  -- The plan for the old count is gone: worked out afresh, nothing kept from it.
  prefs.kept, plan.restored = nil, nil
  t.planned, t.tail, t.mats, t.summary, t.costs = nil, nil, nil, nil, nil
  if plan.multi then
    plan.multi = ns.Goals.NewMulti(plan, plan.multi.ids)
    plan.picked = plan.multi.ids
  end
  local goal = tostring(plan.selected)
  for _, kept in ipairs({ plan.bankSteps, plan.auctionSteps, plan.folds, plan.stops }) do
    if type(kept) == "table" then kept[goal] = nil end
  end
  ns.MarkDirty("plan")
  ForgetViews()
  if active then ns.Planner.Want(active) end
  ns.PlanCheck()
  return true
end

-- Picks one goal, replacing whatever was picked.
function ns.PlanSelect(id)
  local plan = Plan()
  local t = plan and Target(plan, id)
  if not t or t.no or id == "multi" then return false end
  local prefs = plan.profession and ns.Planner.Prefs(plan.profession) or {}
  SelectInProfessionWindow(plan, id)
  if plan.selected ~= id then
    plan.selected = id
    plan.multi, plan.picked = nil, nil
    prefs.selected, prefs.picked = id, nil
    ns.MarkDirty("plan")
    -- A new goal: its plan is worked out now, from what you have at this moment.
    Want(true)
  else
    -- The goal already picked: a plan under way stays as it is.
    Want()
  end
  ns.PlanCheck()
  return true
end

-- Fills a tooltip with an item's own tooltip, the one the game shows for it anywhere: its
-- stats, armor, level and so on. Returns true if the game had it to show.
local function ItemTooltip(tooltip, item)
  if not (item and tooltip and tooltip.SetHyperlink) then return false end
  local ok = pcall(tooltip.SetHyperlink, tooltip, "item:" .. tostring(item))
  return ok and (tooltip.NumLines and (tooltip:NumLines() or 0) > 0) or false
end

-- The materials one craft takes: for each, what you have against what's needed (bags and
-- bank), and the price of the part you're missing. Then the total still to buy.
local function AddMaterials(tooltip, t, plan)
  if type(t.req) ~= "table" or #t.req == 0 then return end
  local info = type(plan.items) == "table" and plan.items or {}
  tooltip:AddLine("Materials", 1, 0.82, 0)
  local total, unpriced = 0, false
  for _, pair in ipairs(t.req) do
    local item, need = pair[1], pair[2] or 1
    local meta = info[item] or {}
    local right, have = HaveText(item, need)
    local short = math.max(0, need - have)
    if short > 0 then
      if meta.each then
        total = total + short * meta.each
        right = right .. "   " .. GOLD .. Money(short * meta.each) .. "|r"
      elseif HasAuctionator() then
        unpriced = true
        right = right .. "   " .. GREY .. "no price|r"
      end
    end
    local name = meta.name or (C_Item and C_Item.GetItemNameByID and Try(C_Item.GetItemNameByID, item))
      or ("item " .. tostring(item))
    tooltip:AddDoubleLine(IconText(item) .. tostring(name), right, 1, 1, 1, 1, 1, 1)
  end
  if total > 0 or unpriced then
    tooltip:AddDoubleLine("Still to buy", GOLD .. "about " .. Money(total) .. "|r" .. (unpriced and " +" or ""),
      0.7, 0.7, 0.7, 1, 1, 1)
  else
    tooltip:AddLine("You have enough to make " .. (CanMake(t) or 1) .. " (bags and bank).", 0.25, 1, 0.25)
  end
  tooltip:AddLine(" ")
end

-- A goal's tooltip: the crafted item's own tooltip with its stats, then the materials (what
-- you have, what's needed, what the rest costs), then where the recipe comes from and what
-- the plan for it comes to.
local function GoalTooltip(t, plan)
  return function(tooltip)
    if ItemTooltip(tooltip, t.icon) then
      tooltip:AddLine(" ")
    else
      tooltip:AddLine(tostring(t.name), 1, 1, 1)
    end
    AddMaterials(tooltip, t, plan)
    for _, line in ipairs(type(t.tip) == "table" and t.tip or {}) do
      tooltip:AddLine(line, 1, 0.82, 0, true)
    end
    if t.no then
      tooltip:AddLine(t.no, 1, 0.25, 0.25, true)
    elseif t.summary then
      tooltip:AddLine(t.summary, 0.7, 0.7, 0.7, true)
    end
  end
end

-- After a pick, every level of the dropdown closes: the list you picked from and the one it
-- opened out of. ("Close" alone only shuts the innermost list.)
local function CloseDropdowns()
  if window then
    for _, dropdown in ipairs(window.goals or {}) do
      if type(dropdown.CloseMenu) == "function" then pcall(dropdown.CloseMenu, dropdown) end
    end
    if window.prof and type(window.prof.CloseMenu) == "function" then pcall(window.prof.CloseMenu, window.prof) end
  end
  return MenuResponse and (MenuResponse.CloseAll or MenuResponse.Close) or nil
end

-- Fills the goal dropdown each time it opens: the skill checkpoints first, then the recipes
-- in groups by where they come from. A goal that can't be planned yet is listed but can't be
-- picked.
-- `index` is which goal dropdown this is: the first, or one added below it for another goal.
local function GoalMenu(_, root, index)
  index = index or 1
  local plan = Plan()
  if not plan then return end
  if type(plan.targets) ~= "table" then plan = { targets = {}, groups = {} } end
  if type(plan.groups) ~= "table" then return end
  local byId = {}
  for _, t in ipairs(plan.targets) do byId[t.id] = t end
  local picked = PickedIds(plan)
  local elsewhere = {}
  for i, id in ipairs(picked) do
    if i ~= index then elsewhere[id] = true end
  end
  -- A dropdown holding one of several goals can give its goal up.
  if picked[index] and #picked > 1 and root.CreateButton then
    root:CreateButton("|cffff8040Remove this goal|r", function()
      ns.PlanPick(index, nil)
      return CloseDropdowns()
    end)
  end
  local function add(parent, t, pct)
    local radio = parent:CreateRadio(GoalLabel(t, plan, true, pct),
      function() return picked[index] == t.id end,
      function()
        ns.PlanPick(index, t.id)
        return CloseDropdowns()
      end, t.id)
    -- A goal already in another dropdown can't be picked twice.
    if elsewhere[t.id] and radio.SetEnabled then radio:SetEnabled(false) end
    if t.no and radio.SetEnabled then radio:SetEnabled(false) end
    if radio.SetTooltip then radio:SetTooltip(GoalTooltip(t, plan)) end
  end
  local recipesTitled = false
  for _, group in ipairs(plan.groups) do
    local ids = type(group.ids) == "table" and group.ids or {}
    if group.flat then
      root:CreateTitle(tostring(group.label))
      for _, id in ipairs(ids) do
        if byId[id] then add(root, byId[id]) end
      end
    else
      if not recipesTitled then
        root:CreateTitle("Recipes")
        recipesTitled = true
      end
      local sub = root:CreateButton((GROUP_COLOR[group.kind] or WHITE) .. tostring(group.label) .. "|r")
      -- Long groups scroll.
      if sub.SetScrollMode and #ids > 20 then sub:SetScrollMode(20 * 20) end
      if type(group.sections) == "table" and #group.sections > 0 then
        -- Tiers: a heading for each slot at each level, then every option for it.
        for _, section in ipairs(group.sections) do
          sub:CreateTitle(tostring(section.label))
          local pcts = type(section.pct) == "table" and section.pct or {}
          for i, id in ipairs(type(section.ids) == "table" and section.ids or {}) do
            if byId[id] then add(sub, byId[id], pcts[i]) end
          end
        end
      else
        for _, id in ipairs(ids) do
          if byId[id] then add(sub, byId[id]) end
        end
      end
    end
  end
end

-- The profession dropdown, above the goals: your professions, then the ones you haven't learned,
-- to see what one would cost to level.
local function ProfessionMenu(_, root)
  local key = ns.PlayerKey()
  for _, name in ipairs(PlanNames()) do
    if not ns.P.browse[name] or (ns.P.Prof(key, name) or {}).unlearned == nil then
      root:CreateRadio(name,
        function() return active == name end,
        function()
          ns.PlanShowProfession(name)
          return CloseDropdowns()
        end, name)
    end
  end
  local others = ns.P.Unlearned(key)
  if #others > 0 and root.CreateButton then
    local sub = root:CreateButton(GREY .. "Professions you haven't learned|r")
    for _, o in ipairs(others) do
      local name, line = o.name, o.line
      sub:CreateRadio(name,
        function() return active == name end,
        function()
          ns.PlanBrowse(name, line)
          return CloseDropdowns()
        end, name)
    end
  end
end

-- Shows the goals of a profession you haven't learned (worked out as if you'd just learned it).
function ns.PlanBrowse(name, line)
  ns.P.browse[name] = line
  ns.Planner.Plans()
  return ns.PlanShowProfession(name)
end

----------------------------------------------------------------------
-- The window
----------------------------------------------------------------------

local WIDTH, HEIGHT = 384, 512
-- The header: everything shares one left edge (clear of the portrait) and one right edge, in
-- rows the same distance apart.
local HEADER_LEFT, HEADER_RIGHT, HEADER_ROW = 70, 14, 28
-- The summary panel under the dropdowns: PLATE_TOP for the figures, then PLATE_ROW for the
-- three choices for what's made; PLATE_PAD in from its edge, PLATE_GAP above and below it.
local PLATE_TOP, PLATE_ROW, PLATE_PAD, PLATE_GAP = 46, 44, 10, 3
local MODE_GAP = 4
-- What becomes of what the leveling makes: the three choices in the summary panel.
local MODES = {
  vendor = { name = "Sell to a vendor", title = "Sell crafts to a vendor",
    tip = "Picks the recipes that cost least after a vendor has paid for what you make, and counts that. "
      .. "A sell step follows each batch. You lay out more gold than with \"Keep them\", and get most of it back." },
  disenchant = { name = "Disenchant", title = "Disenchant crafts, sell the materials",
    tip = "Counts what the dust, essences and shards from disenchanting your crafts fetch at the auction house "
      .. "(lowest price, less its 5% cut), from Wowhead's Forever disenchant records. What can't be disenchanted, "
      .. "or pays more at a vendor, goes to a vendor. Needs an enchanter: you, or one you can mail. Selling a lot "
      .. "at once can fetch less than today's lowest price. The plan and what you spend are the same as with "
      .. "\"Sell to a vendor\": only what comes back differs." },
  keep = { name = "Keep them", title = "Keep what you make",
    tip = "Sells nothing: picks the recipes that take the least gold to buy." },
}
local PLATE_H = PLATE_TOP + PLATE_ROW + 2
local ROW_WIDTH = WIDTH - 20 - 16 - 22 -- inset, padding, scroll bar

local function ProfessionIcon(name)
  if name and GetProfessions and GetProfessionInfo then
    for _, index in ipairs({ GetProfessions() }) do
      local profName, icon = GetProfessionInfo(index)
      if profName == name and icon then return icon end
    end
  end
  return [[Interface\Icons\INV_Misc_Note_01]]
end

local function Host()
  return _G.ProfessionsFrame or _G.TradeSkillFrame
end

-- The profession whose window is open right now, or nil.
local function OpenProfession()
  local host = Host()
  if not (host and host.IsShown and host:IsShown()) then return nil end
  local T = C_TradeSkillUI
  if T and T.GetBaseProfessionInfo then
    local base = Try(T.GetBaseProfessionInfo)
    local name = base and base.professionName
    if type(name) == "string" and name ~= "" then return name end
    local child = T.GetChildProfessionInfo and Try(T.GetChildProfessionInfo)
    name = child and child.professionName
    if type(name) == "string" and name ~= "" then return name end
    -- The game doesn't always name the profession. Its recipe list still says which it is:
    -- every recipe belongs to one profession.
    for i, recipe in ipairs(Try(T.GetAllRecipeIDs) or {}) do
      local known = ns.recipeProf and ns.recipeProf[recipe]
      if known then return known end
      if i >= 40 then break end
    end
  end
  if GetTradeSkillLine then
    local line = Try(GetTradeSkillLine)
    if type(line) == "string" and line ~= "" and line ~= "UNKNOWN" then return line end
  end
  return nil
end

ns.PlanOpenProfession = OpenProfession

-- Where the window goes: where you last dragged it, else the right of the screen. It never
-- moves by itself.
local function Place()
  window:ClearAllPoints()
  window:SetSize(WIDTH, HEIGHT)
  local ui = ns.db and ns.db.account.ui
  local pos = ui and ui.planPos
  if type(pos) == "table" and type(pos.x) == "number" and type(pos.y) == "number" then
    window:SetPoint(pos.point or "TOPLEFT", UIParent, pos.point or "TOPLEFT", pos.x, pos.y)
  else
    window:SetPoint("RIGHT", UIParent, "RIGHT", -120, 40)
  end
end

-- Open or closed, kept between sessions: it stays as you left it.
local function SaveOpen(open)
  local ui = ns.db and ns.db.account.ui
  if ui then ui.planOpen = open and true or nil end
end

local function RowTooltip(self)
  local step = self.step
  if not step then return end
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  -- The item's own tooltip first (stats and all), then what this row is about.
  local shown = ItemTooltip(GameTooltip, step.icon or step.item)
  if shown then GameTooltip:AddLine(" ") end
  if step.title then
    GameTooltip:AddLine(step.title, 1, 1, 1, true)
    if step.sub then GameTooltip:AddLine(step.sub, 1, 0.82, 0, true) end
  elseif not shown or step.k then
    GameTooltip:AddLine(step.text or "", 1, 1, 1, true)
  end
  if step.note then GameTooltip:AddLine(step.note, 1, 0.82, 0, true) end
  -- Where it sends you, when any place of a kind will do: the nearest one you've been to.
  local place, _, _, placeName, npc = PlaceOf(step)
  if step.near then
    if place then
      GameTooltip:AddLine("Nearest: " .. tostring(npc and npc.name or placeName)
        .. ((npc and (npc.subzone or npc.zone)) and (" in " .. tostring(npc.subzone or npc.zone)) or ""), 0.7, 0.7, 0.7, true)
    else
      GameTooltip:AddLine(step.near == "crates" and "Where crates are handed in isn't recorded yet: it's remembered the first time you hand one in."
        or ("No " .. (NEAR_LABEL[step.near] or "place"):lower() .. " is recorded yet: visit one and it will be."),
        0.7, 0.7, 0.7, true)
    end
  end
  if (step.teach or step.pattern or step.k == "buy") and place and type(npc) == "table" and npc.name and npc.name ~= step.where
    and not (step.at and tostring(step.at):find(tostring(npc.name), 1, true)) then
    GameTooltip:AddLine("Nearest now: " .. tostring(npc.name) .. (npc.zone and (" in " .. tostring(npc.zone)) or ""), 0.7, 0.7, 0.7, true)
  end
  -- Pointing the way is TomTom's: without it, clicks only craft or search the auction house.
  if not HasTomTom() then place = nil end
  -- By way of a flight master, when that's quicker.
  if place then
    local _, px, py = PlaceOf(step)
    local stops = RouteTo(place, px, py, placeName or step.where or step.title)
    if #stops > 1 then GameTooltip:AddLine("Quickest: " .. RouteText(stops), 0.5, 0.8, 1, true) end
  end
  -- What a click does here.
  local hint
  if step.k == "craft" and step.spell and ns.PlanEnchantOf and ns.PlanEnchantOf(step) then
    hint = "Click for the QM Enchant macro: press it once an enchant. It goes on the item you wear there (else one in your bags)."
  elseif (step.k == "make" or step.k == "craft") and step.spell then
    hint = "Click to go to the recipe, fill in the amount and start crafting."
  elseif step.k == "collect" or step.k == "bank" then
    hint = place and "Click to point the way there." or nil
  elseif (step.k == "buy" or step.k == nil) and HasAuctionator() then
    hint = "Click to search the auction house when it's open" .. (place and ", or to point the way there." or ".")
  elseif place then
    hint = "Click to point the way there."
  end
  if hint then GameTooltip:AddLine(hint, 0.5, 0.8, 1, true) end
  if (step.k == "buy" or step.k == nil) and type(step.item) == "number" then
    local c = ns.Char()
    local without = c and type(c.planWithout) == "table" and c.planWithout[step.item]
    GameTooltip:AddLine(without and "Right-click: allow buying more again."
      or "Right-click: plan without buying more (only what you hold is used).", 0.5, 0.8, 1, true)
  end
  GameTooltip:Show()
end

----------------------------------------------------------------------
-- Clicking a row
----------------------------------------------------------------------

-- How many of a recipe the materials on hand allow (bags and bank), from the recipe as the
-- profession window listed it. Nil when that isn't recorded.
local function Craftable(plan, spell)
  local c = ns.Char()
  local seen = c and c.recipes and plan.profession and c.recipes[plan.profession]
  local recipe = seen and seen.recipes and seen.recipes[spell]
  if not (recipe and type(recipe.reagents) == "table" and #recipe.reagents > 0) then return nil end
  local can
  for _, r in ipairs(recipe.reagents) do
    local times = math.floor(Count(r.id, true) / math.max(1, r.n or 1))
    if not can or times < can then can = times end
  end
  return can
end

-- Puts a number in the profession window's "how many" box.
local function FillAmount(count)
  local host = Host()
  local page = host and type(host.CraftingPage) == "table" and host.CraftingPage or nil
  local box = page and type(page.CreateMultipleInputBox) == "table" and page.CreateMultipleInputBox or nil
  if box and type(box.SetValue) == "function" and count and count > 0 then
    return (pcall(box.SetValue, box, count))
  end
  return false
end

-- Points TomTom's arrow at a step's place (by way of a flight master when that's quicker).
-- Returns false if the step has no place, or TomTom isn't installed.
local function PointTo(step)
  if not HasTomTom() then return false end
  local map, x, y, name = PlaceOf(step)
  if not map then return false end
  local stops = RouteTo(map, x, y, name or step.title or "the next stop")
  StartArrow("click", stops)
  ns.Print("arrow set to " .. RouteText(stops) .. ".")
  return true
end

-- With the auction house open, searches it for an item (through Auctionator). Returns false
-- when it isn't open or Auctionator isn't there.
local function AuctionSearch(plan, item)
  local open = (AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown())
    or (AuctionFrame and AuctionFrame.IsShown and AuctionFrame:IsShown())
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if not (open and api and api.MultiSearchExact and item) then return false end
  local meta = type(plan.items) == "table" and plan.items[item] or nil
  local name = (meta and meta.name) or (C_Item and C_Item.GetItemNameByID and Try(C_Item.GetItemNameByID, item))
  if not name then return false end
  return (pcall(api.MultiSearchExact, "Quartermaster", { name }))
end

-- A crafting step: go to the recipe, fill in how many, start. The game only lets a craft be
-- started from a click, and only in the window of the recipe's own profession, so when that
-- window isn't open the first click opens it and the next one starts.
local function CraftStep(plan, step)
  local spell = step.spell
  local want = step.n or tonumber(tostring(step.sub or ""):match("(%d+) craft")) or 1
  if step.k == "make" then want = math.max(1, (step.n or 1) - (step.made or 0)) end
  local T = C_TradeSkillUI
  if not SelectInProfessionWindow(plan, "recipe:" .. tostring(spell)) then
    if T and T.OpenRecipe then pcall(T.OpenRecipe, spell) end
    C_Timer.After(0.6, function() ns.Run("planCraft", FillAmount, want) end)
    ns.Print("opening " .. tostring(plan.profession or "the profession") .. ". Click the step again to start crafting.")
    return
  end
  local can = Craftable(plan, spell)
  local count = (can and can < want) and can or want
  if can == 0 then
    ns.Print("you don't have the materials for that yet.")
    return
  end
  FillAmount(count)
  if T and T.CraftRecipe then
    if pcall(T.CraftRecipe, spell, count) then
      if can and can < want then
        ns.Print(("crafting %d of %d: that's what your materials allow."):format(count, want))
      end
      return
    end
  end
  ns.Print("the amount is filled in. Press Create to start.")
end

-- What the plan still needs from the auction house: { { item, name, n } }, the shortfall of every
-- material whose cheapest source is the auction house.
function ns.PlanShoppingItems()
  local v = View()
  local out = {}
  for _, mat in ipairs(v and v.mats or {}) do
    if mat.where == "auction house" and mat.item then
      local short = (mat.need or 0) - Count(mat.item, true)
      if short > 0 then
        local name = mat.name
        local real = C_Item and C_Item.GetItemNameByID and Try(C_Item.GetItemNameByID, mat.item)
        if type(real) == "string" and real ~= "" then name = real end
        out[#out + 1] = { item = mat.item, name = name, n = short }
      end
    end
  end
  return out
end

-- Hands the shopping list to Auctionator as one saved list, "Quartermaster", replaced each time,
-- with how many of each item is still needed. With the auction house open it also opens that
-- list in Auctionator's Shopping tab and searches it. (Auctionator's own quick-search makes a
-- separate "(temporary)" list without the counts, so that isn't used, and any left over from
-- an earlier version is removed.)
local LIST_NAME = "Quartermaster"
local listMade -- what the list last made held ("item:n,item:n"), so it's only remade when that changes

-- Makes (or replaces) the "Quartermaster" list in Auctionator. Quiet: says nothing in chat.
local function MakeList(items, quiet)
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if not (api and api.CreateShoppingList) then
    if not quiet then ns.Print("Auctionator isn't loaded, so there's no shopping list to make.") end
    return false
  end
  local strings = {}
  for _, it in ipairs(items) do
    -- So a search of the list that finds none of it is known to be about this item (PlannerJobs.lua).
    if ns.Planner and ns.Planner.NoteSearchName then ns.Planner.NoteSearchName(it.name, it.item) end
    local str
    if api.ConvertToSearchString then
      local ok, made = pcall(api.ConvertToSearchString, "Quartermaster",
        { searchString = it.name, isExact = true, quantity = it.n })
      if ok then str = made end
    end
    strings[#strings + 1] = str or ('"' .. it.name .. '"')
  end
  if not pcall(api.CreateShoppingList, "Quartermaster", LIST_NAME, strings) then
    if not quiet then ns.Print("Auctionator couldn't make the shopping list.") end
    return false
  end
  local sig = {}
  for _, it in ipairs(items) do sig[#sig + 1] = it.item .. ":" .. it.n end
  listMade = table.concat(sig, ",")
  local manager = Auctionator.Shopping and Auctionator.Shopping.ListManager
  pcall(function()
    -- Lists from earlier versions of this addon.
    for _, old in ipairs({ "Quartermaster (temporary)", "Quartermaster (Temporary)" }) do
      if manager:GetIndexForName(old) then manager:Delete(old) end
    end
    for i = manager:GetCount(), 1, -1 do
      local name = manager:GetByIndex(i):GetName()
      if type(name) == "string" and name:find("^Quartermaster: ") then manager:Delete(name) end
    end
  end)
  return true
end

-- Keeps Auctionator's "Quartermaster" list in step with the goal picked, by itself: made when a
-- goal's plan is worked out, remade when what's still to buy changes. Nothing when no goal is
-- picked or nothing is left to buy there.
local function AutoList(v)
  if not (v and v.ready and v.plan and v.plan.selected and HasAuctionator()) then return end
  local items = ns.PlanShoppingItems()
  if #items == 0 then return end
  local sig = {}
  for _, it in ipairs(items) do sig[#sig + 1] = it.item .. ":" .. it.n end
  if table.concat(sig, ",") == listMade then return end
  MakeList(items, true)
end
ns.PlanAutoList = AutoList

function ns.PlanShoppingList()
  local items = ns.PlanShoppingItems()
  if #items == 0 then
    ns.Print("nothing left to buy at the auction house for this plan.")
    return false
  end
  if not MakeList(items, false) then return false end
  ns.Print(('Auctionator shopping list "%s" has %d item%s, with how many of each you need.'):format(
    LIST_NAME, #items, #items == 1 and "" or "s"))
  local manager = Auctionator.Shopping and Auctionator.Shopping.ListManager
  local open = (AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown())
    or (AuctionFrame and AuctionFrame.IsShown and AuctionFrame:IsShown())
  if open then
    pcall(function()
      if AuctionatorTabs_Shopping then AuctionatorTabs_Shopping:Click() end
      local list = manager:GetByName(LIST_NAME)
      local bus = Auctionator.EventBus
      bus:RegisterSource(ns.PlanShoppingList, "Quartermaster shopping list")
        :Fire(ns.PlanShoppingList, Auctionator.Shopping.Tab.Events.ListSearchRequested, list)
        :UnregisterSource(ns.PlanShoppingList)
    end)
  else
    -- Not at the auction house: point the way to the nearest one you've used.
    PointTo({ near = "auctioneer" })
  end
  return true
end

-- What clicking a row does.
-- Plan without buying any more of an item (right-click on a buy step or a material): what you hold
-- is used and the plan is worked out again around the rest. Right-click again (on the material) to
-- allow it. Returns true when it changed.
function ns.PlanToggleWithout(item)
  local c = ns.Char()
  if not (c and type(item) == "number") then return false end
  c.planWithout = type(c.planWithout) == "table" and c.planWithout or {}
  local name = (C_Item and C_Item.GetItemNameByID and Try(C_Item.GetItemNameByID, item)) or ("item " .. item)
  if c.planWithout[item] then
    c.planWithout[item] = nil
    ns.Print(("planning with %s again: buying more is allowed."):format(name))
  else
    c.planWithout[item] = true
    ns.Print(("planning without buying any more %s: only what you hold is used. Right-click it in the materials to allow it again."):format(name))
  end
  local plan = Plan()
  local prefs = plan and plan.profession and ns.Planner.Prefs(plan.profession)
  -- The plan you were following is worked out again from here, around it.
  if prefs then prefs.kept = nil end
  if plan then plan.restored = nil end
  ns.MarkDirty("plan")
  ns.PlanRefresh()
  return true
end

local function RowClick(self, button)
  local step, v = self.step, View()
  if not (step and v) then return end
  local plan, k = v.plan, step.k
  if button == "RightButton" then
    if (k == "buy" or k == nil) and type(step.item) == "number" then ns.PlanToggleWithout(step.item) end
    return
  end
  if k == "craft" and step.spell and ns.PlanEnchantOf(step) then
    ns.PlanEnchantClick(plan, step)
  elseif (k == "make" or k == "craft") and step.spell then
    CraftStep(plan, step)
  elseif k == "auction" then
    -- The auction house stop: with it open, the Shopping list (made and searched); else the way there.
    local open = (AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown())
      or (AuctionFrame and AuctionFrame.IsShown and AuctionFrame:IsShown())
    if open then
      ns.PlanShoppingList()
    elseif not PointTo(step) then
      ns.Print("open the auction house and click this again for the shopping list.")
    end
  elseif k == "buy" or k == nil then
    -- A buying step, or a material: the auction house if it's open, else the way there.
    if AuctionSearch(plan, step.item) then return end
    if not PointTo(step) and k then
      if step.where then
        ns.Print("that's at " .. step.where .. ".")
      elseif HasAuctionator() then
        ns.Print("open the auction house and click this again to search for it.")
      end
    end
  elseif (k == "learn" or k == "rank" or k == "writ" or k == "sell" or k == "currency" or k == "collect" or k == "bank") and HasTomTom() then
    if not PointTo(step) then
      if step.near then
        ns.Print(step.near == "crates" and "where crates are handed in isn't recorded yet. It's remembered the first time you hand one in."
          or ("no " .. (NEAR_LABEL[step.near] or "place"):lower() .. " is recorded yet. Visit one and the arrow will know the way next time."))
      elseif step.sub then
        ns.Print(step.sub .. ".")
      end
    end
  end
end

local function NewRow(parent)
  local row = CreateFrame("Button", nil, parent)
  row:SetWidth(ROW_WIDTH)
  row:EnableMouse(true)
  if row.RegisterForClicks then row:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
  -- Forever's list-row card; the step you're on lit gold; a faint highlight under the pointer, so
  -- rows read as clickable.
  local card = row:CreateTexture(nil, "BACKGROUND")
  card:SetAllPoints()
  ns.Art(card, ns.ART.row, 8, 1, 1, 1, 0.03)
  row.lit = row:CreateTexture(nil, "BORDER")
  row.lit:SetAllPoints()
  ns.Art(row.lit, ns.ART.rowOn, 8, 1, 0.82, 0, 0.12)
  row.lit:SetAlpha(0.8)
  row.lit:Hide()
  local glow = row:CreateTexture(nil, "HIGHLIGHT")
  glow:SetAllPoints()
  glow:SetColorTexture(1, 0.9, 0.6, 0.08)
  row:SetScript("OnClick", RowClick)
  row:SetScript("OnEnter", RowTooltip)
  row:SetScript("OnLeave", function() GameTooltip:Hide() end)
  local ok, check = pcall(CreateFrame, "CheckButton", nil, row, "UICheckButtonTemplate")
  if ok and check then
    check:SetSize(22, 22)
    check:SetPoint("TOPLEFT", 2, -6)
    check:SetScript("OnClick", function(self) ns.PlanToggleStep(self.index) end)
    row.check = check
  end
  row.icon = ns.SlotIcon(row, 26)
  row.top = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  row.top:SetJustifyH("LEFT")
  row.top:SetWordWrap(false)
  row.tag = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.tag:SetJustifyH("RIGHT")
  row.tag:SetWordWrap(false)
  row.sub = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.sub:SetJustifyH("LEFT")
  row.sub:SetWordWrap(true)
  return row
end

-- How old the auction prices behind a plan are: "Auction prices: today", "... 1 day old",
-- "... up to 3 days old" (orange past two days). Auctionator keeps prices by the day, so that's
-- as fine as it gets. Nil when nothing in the plan is priced at the auction house.
local function PriceAgeText(mats)
  if not (ns.P and ns.P.SeenDaysAgo) then return nil end
  local oldest
  for _, mat in ipairs(mats or {}) do
    if mat.where == "auction house" and mat.item then
      local ok, age = pcall(ns.P.SeenDaysAgo, mat.item)
      if ok and type(age) == "number" and (not oldest or age > oldest) then oldest = age end
    end
  end
  if not oldest then return nil end
  if oldest <= 0 then return GREY .. "Auction prices: today|r" end
  if oldest == 1 then return GREY .. "Auction prices: 1 day old|r" end
  return (oldest > 2 and "|cffff8040" or GREY) .. "Auction prices: up to " .. oldest .. " days old|r"
end

-- The materials table's columns, right to left: { key, label, right edge offset, width }.
-- The cost column is wide enough for "12g 34s 56c" on one line.
local MAT_COLS = {
  { "cost", "Cost", -8, 68 }, { "buy", "Buy", -78, 28 }, { "need", "Need", -108, 28 },
  { "bank", "Bank", -138, 28 }, { "bags", "Bags", -168, 28 },
}
local MAT_NAME_RIGHT = -196
local MAT_H, ROW_GAP, BAND_H = 22, 2, 22

-- Spacing inside the list, the same everywhere: the edge padding, and the gap between blocks.
local PAD, GAP = 4, 10

local function MatColumns(row)
  if row.cols then return row.cols end
  row.cols = {}
  for _, col in ipairs(MAT_COLS) do
    local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetJustifyH("RIGHT")
    fs:SetWidth(col[4])
    if fs.SetWordWrap then fs:SetWordWrap(false) end
    fs:SetPoint("TOPRIGHT", row, "TOPRIGHT", col[3], -6)
    row.cols[col[1]] = fs
  end
  return row.cols
end

local function HideColumns(row)
  for _, fs in pairs(row.cols or {}) do fs:Hide() end
end

-- One step: tick box, icon, numbered title, progress on the right, colored detail below.
local function LayoutStep(row, i, step, current)
  row.step = step
  HideColumns(row)
  row.icon:ClearAllPoints(); row.top:ClearAllPoints(); row.tag:ClearAllPoints(); row.sub:ClearAllPoints()
  if row.check then
    row.check.index = i
    row.check:SetChecked(step.done and true or false)
    row.check:Show()
  end
  row.icon:SetSize(24, 24)
  row.icon:SetPoint("TOPLEFT", 28, -6)
  row.icon:SetTexture(IconOf(step) or QUESTION_MARK)
  if row.icon.SetDesaturated then row.icon:SetDesaturated(step.done and true or false) end
  row:SetAlpha(step.done and 0.6 or 1)
  if row.lit then row.lit:SetShown(i == current and not step.done) end

  -- Progress, on the right: red while short, green when there.
  local tag = ""
  if step.done then
    tag = GREEN .. "done|r"
  else
    local have, need = Progress(step)
    if have and need then
      tag = (have >= need and GREEN or RED) .. have .. "/" .. need .. "|r"
    elseif step.k == "sell" and step.item then
      local left = Count(step.item, false)
      if left > 0 then tag = GOLD .. left .. " in bags|r" end
    end
  end
  row.tag:SetPoint("TOPRIGHT", -8, -7)
  row.tag:SetText(tag)

  -- The step you're on is gold, like a tracked quest; later ones white; finished ones grey.
  local title = tostring(step.title or step.text or "")
  row.top:SetPoint("TOPLEFT", row.icon, "TOPRIGHT", 8, -1)
  row.top:SetPoint("RIGHT", row.tag, "LEFT", -6, 0)
  row.top:SetText((step.done and GREY or (i == current and GOLD or WHITE)) .. i .. ". " .. title .. "|r")

  local sub = step.sub
  -- Something a trainer teaches: when a trainer known to teach it is nearer than the one the plan
  -- named, the row names that one (the plan itself stays as it was worked out).
  if (step.teach or step.pattern) and not step.done then
    local place, _, _, name, npc = PlaceOf(step)
    if place and npc and (npc.npc or step.pattern) and name and name ~= step.where
      and not (step.sub and tostring(step.sub):find(tostring(name), 1, true)) then
      sub = (step.k == "rank" and "At " or "") .. tostring(name) .. (npc.zone and (" in " .. tostring(npc.zone)) or "")
        .. (step.cost and (", " .. Money(step.cost)) or "")
        .. ((step.k == "rank" and (step.cap or 0) > 0) and (". It raises the cap past " .. step.cap) or "")
    end
  end
  -- A vendor buy of an ordinary good: the nearest seller from here now (PlaceOf), with the price.
  if step.k == "buy" and not step.done and step.at then
    local place, _, _, _, npc = PlaceOf(step)
    if place and type(npc) == "table" and npc.name and npc.unit == nil and step.at ~= nil then
      local here = tostring(npc.name) .. (npc.zone and (" in " .. tostring(npc.zone)) or "")
      if here ~= step.at then
        sub = here .. ((step.unit and step.n) and (", " .. Money(math.floor(step.unit * step.n + 0.5))) or "")
      end
    end
  end
  row.sub:SetPoint("TOPLEFT", row.top, "BOTTOMLEFT", 0, -3)
  -- A set width, not a right-hand anchor: the game only knows a wrapped line's height once its
  -- width is known, and an anchored one isn't until the next frame (long lines ran over the row below).
  row.sub:SetWidth(ROW_WIDTH - 70)
  sub = sub and ((step.done and GREY or KIND_COLOR[step.k] or WHITE) .. sub .. "|r")
  local luck
  if step.k == "craft" and step.carried then
    luck = ("|cff9d9d9dUnlucky: %s %d after the %d crafts planned. The next recipe makes up the rest.|r")
      :format(tostring(step.profession), step.carried, step.n)
  elseif Behind(step) then
    luck = ("|cffff8040Unlucky: %s %d, and this recipe gives no more points. Press Refresh to plan the rest from here.|r")
      :format(tostring(step.profession), step.stuck)
  elseif step.k == "craft" and (step.extra or 0) > 0 then
    luck = ("|cffff8040Unlucky: %s was %d after the crafts planned, so about %d more are needed (bought in the step above).|r")
      :format(tostring(step.profession), step.extraAt or 0, step.extra)
  end
  if luck then sub = (sub and (sub .. "\n") or "") .. luck end
  row.sub:SetText(sub or "")
  local h = math.max(36, 24 + (sub and (row.sub:GetStringHeight() or 10) or 0) + 6)
  row:SetHeight(h)
  return h
end

-- One material: small icon, name, what you have against what the plan needs, and what the
-- part you're short would cost. Returns the row's height and that cost.
-- One material as a table row: name, then how many are in your bags, in your bank, how many the
-- plan needs, how many you still have to buy (red), and what those cost.
-- Returns the row's height and that cost.
local function LayoutMat(row, mat)
  local need = mat.need or 0
  local bags = Count(mat.item, false)
  local bank = math.max(0, Count(mat.item, true) - bags)
  local short = math.max(0, need - bags - bank)
  local cost = (short > 0 and mat.each) and short * mat.each or 0
  -- Where to get it, for a click: its vendor, or the nearest auctioneer.
  row.step = { item = mat.item, text = mat.name, map = mat.map, x = mat.x, y = mat.y, near = mat.near,
    where = mat.where ~= "auction house" and mat.where or nil }
  if mat.each then
    row.step.note = (mat.guess and "About " or "") .. Money(mat.each) .. " each at "
      .. (mat.where == "auction house" and "the auction house" or tostring(mat.where or "a vendor"))
      .. (mat.guess and " (an estimate)" or "")
  end
  -- What your other characters could mail over: "(+12 on Ana Brightwood)".
  if mat.also then row.step.note = (row.step.note and (row.step.note .. "  ") or "") .. "(" .. mat.also .. ")" end
  -- An auction buy the last whole scan found none of: the plan was made when there were some.
  local gone = short > 0 and mat.where == "auction house" and ns.P and ns.P.Unlisted and Try(ns.P.Unlisted, mat.item) == true
  if gone then
    row.step.note = (row.step.note and (row.step.note .. "  ") or "")
      .. "None were listed when the auction house was last scanned. Refresh works the plan out without it."
  end
  row.icon:ClearAllPoints(); row.top:ClearAllPoints(); row.tag:ClearAllPoints(); row.sub:ClearAllPoints()
  if row.check then row.check:Hide() end
  if row.lit then row.lit:Hide() end
  row:SetAlpha(1)
  row.icon:SetSize(16, 16)
  row.icon:SetPoint("TOPLEFT", 6, -3)
  row.icon:SetTexture(Try(GetItemIcon, mat.item) or QUESTION_MARK)
  if row.icon.SetDesaturated then row.icon:SetDesaturated(false) end
  row.tag:SetText("")
  row.top:SetPoint("TOPLEFT", row.icon, "TOPRIGHT", 6, -2)
  row.top:SetPoint("RIGHT", row, "RIGHT", MAT_NAME_RIGHT, 0)
  row.top:SetText(WHITE .. tostring(mat.name or ("item " .. tostring(mat.item))) .. "|r")
  row.sub:SetText("")
  local cols = MatColumns(row)
  local function num(n, color) return n > 0 and (color .. n .. "|r") or (GREY .. "-|r") end
  cols.bags:SetText(num(bags, WHITE))
  cols.bank:SetText(num(bank, WHITE))
  cols.need:SetText(WHITE .. need .. "|r")
  cols.buy:SetText(short > 0 and (RED .. short .. "|r") or (GREEN .. "0|r"))
  cols.cost:SetText(short == 0 and "" or (gone and (RED .. "not listed|r")) or (mat.each and (GOLD .. Money(cost) .. "|r")
    or (HasAuctionator() and (GREY .. "no price|r") or "")))
  for _, fs in pairs(cols) do fs:Show() end
  row:SetHeight(MAT_H)
  return MAT_H, cost
end

local function Build()
  if window then return window end
  local name = "QuartermasterPlanFrame"
  local frame = CreateFrame("Frame", name, UIParent, "PortraitFrameTemplate")
  frame:SetSize(WIDTH, HEIGHT)
  frame:SetFrameStrata("MEDIUM")
  frame:SetToplevel(true)
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
  -- Dragged, it stays where you put it, also after a /reload.
  frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    self.beside = nil
    local ui = ns.db and ns.db.account.ui
    local left, top = self:GetLeft(), self:GetTop()
    if ui and left and top then
      local scale = self:GetEffectiveScale() / UIParent:GetEffectiveScale()
      ui.planPos = { point = "TOPLEFT", x = ns.Round(left * scale, 1), y = ns.Round(top * scale - UIParent:GetHeight(), 1) }
    end
  end)
  -- Only the minimap button, /qm and the close button open or close it.
  frame:SetScript("OnHide", function() if not frame.hiddenByCode then SaveOpen(false) end end)
  frame:SetScript("OnShow", function() SaveOpen(true) end)
  ns.Stone(frame)

  -- Two dropdowns at the top, the game's own (as its settings windows use): which profession,
  -- then which goal.
  local okProf, prof = pcall(CreateFrame, "DropdownButton", nil, frame, "WowStyle1DropdownTemplate")
  if okProf and prof and prof.SetupMenu then
    prof:SetPoint("TOPLEFT", HEADER_LEFT, -32)
    prof:SetPoint("RIGHT", frame, "RIGHT", -HEADER_RIGHT, 0)
    prof:SetHeight(24)
    pcall(prof.SetupMenu, prof, ProfessionMenu)
    prof:Hide()
    frame.prof = prof
  end
  -- How many to craft, left of each recipe goal's dropdown (under the portrait): type a number,
  -- use the arrows, or the mouse wheel (the user, 2026-11-24).
  frame.counts = {}
  function frame.CountBox(i)
    if frame.counts[i] then return frame.counts[i] end
    local box = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
    box:SetSize(30, 20)
    box:SetPoint("TOPLEFT", 18, -32 - i * HEADER_ROW - 2)
    box:SetAutoFocus(false)
    box:SetNumeric(true)
    box:SetMaxLetters(3)
    box:SetJustifyH("CENTER")
    box:EnableMouseWheel(true)
    local function set(n)
      box:ClearFocus()
      if not ns.PlanSetCount(i, n) then box:SetText(tostring(ns.PlanCount(i) or 1)) end
    end
    box:SetScript("OnEnterPressed", function(self) set(self:GetNumber()) end)
    box:SetScript("OnEditFocusLost", function(self)
      local n = ns.PlanCount(i)
      if n and self:GetNumber() ~= n then set(self:GetNumber()) end
    end)
    box:SetScript("OnEscapePressed", function(self)
      self:SetText(tostring(ns.PlanCount(i) or 1))
      self:ClearFocus()
    end)
    box:SetScript("OnMouseWheel", function(_, delta)
      local n = ns.PlanCount(i)
      if n then set(n + (delta > 0 and 1 or -1)) end
    end)
    box:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("How many to craft")
      GameTooltip:AddLine("Type a number and press Enter, or use the arrows or the mouse wheel.", 1, 1, 1, true)
      GameTooltip:Show()
    end)
    box:SetScript("OnLeave", function() GameTooltip:Hide() end)
    local function arrow(dir, delta)
      local b = CreateFrame("Button", nil, frame)
      b:SetSize(16, 11)
      b:SetNormalTexture([[Interface\Buttons\Arrow-]] .. dir .. [[-Up]])
      b:SetPushedTexture([[Interface\Buttons\Arrow-]] .. dir .. [[-Down]])
      b:SetHighlightTexture([[Interface\Buttons\UI-Common-MouseHilight]], "ADD")
      b:SetScript("OnClick", function()
        local n = ns.PlanCount(i)
        if n then set(n + delta) end
      end)
      return b
    end
    box.up = arrow("Up", 1)
    box.up:SetPoint("BOTTOMLEFT", box, "RIGHT", 2, 0)
    box.down = arrow("Down", -1)
    box.down:SetPoint("TOPLEFT", box, "RIGHT", 2, 0)
    function box.ShowCount(n)
      if n then
        if not box:HasFocus() then box:SetText(tostring(n)) end
        box:Show() box.up:Show() box.down:Show()
      else
        box:Hide() box.up:Hide() box.down:Hide()
      end
    end
    box.ShowCount(nil)
    frame.counts[i] = box
    return box
  end
  -- One goal dropdown for each goal picked, and one more below them to add another.
  frame.goals = {}
  function frame.GoalDropdown(i)
    if frame.goals[i] then return frame.goals[i] end
    local okGoal, goal = pcall(CreateFrame, "DropdownButton", nil, frame, "WowStyle1DropdownTemplate")
    if not (okGoal and goal and goal.SetupMenu) then return nil end
    goal:SetPoint("TOPLEFT", HEADER_LEFT, -32 - i * HEADER_ROW)
    goal:SetPoint("RIGHT", frame, "RIGHT", -HEADER_RIGHT, 0)
    goal:SetHeight(24)
    pcall(goal.SetupMenu, goal, function(dropdown, root) GoalMenu(dropdown, root, i) end)
    goal:Hide()
    frame.goals[i] = goal
    frame.CountBox(i)
    return goal
  end
  frame.goal = frame.GoalDropdown(1)

  -- The summary panel under the dropdowns: the figure that matters, large ("Cost", or "Net
  -- cost" when selling crafts to a vendor is ticked), the gold you have at the right, and under
  -- them the three choices for what's made, each with what the goal then nets. The user,
  -- 2026-12-04: "can you just make this addon prettier? organize it better".
  local plate = ns.Sheet(frame)
  plate:SetPoint("TOPLEFT", 10, -32 - 2 * HEADER_ROW - PLATE_GAP)
  plate:SetPoint("RIGHT", frame, "RIGHT", -10, 0)
  plate:SetHeight(PLATE_H)
  frame.plate = plate
  plate.caption = plate:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
  plate.caption:SetPoint("TOPLEFT", PLATE_PAD, -PLATE_PAD)
  plate.big = plate:CreateFontString(nil, "ARTWORK", "GameFontHighlightLarge")
  plate.big:SetPoint("TOPLEFT", plate.caption, "BOTTOMLEFT", 0, -3)
  plate.haveCaption = plate:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
  plate.haveCaption:SetPoint("TOPRIGHT", -PLATE_PAD, -PLATE_PAD)
  plate.haveCaption:SetText("You have")
  plate.have = plate:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
  plate.have:SetPoint("TOPRIGHT", plate.haveCaption, "BOTTOMRIGHT", 0, -4)
  -- A thin line between the figures and the tick box's row.
  plate.rule = plate:CreateTexture(nil, "ARTWORK")
  plate.rule:SetColorTexture(0.55, 0.43, 0.24, 0.35)
  plate.rule:SetHeight(1)
  plate.rule:SetPoint("TOPLEFT", PLATE_PAD, -PLATE_TOP)
  plate.rule:SetPoint("RIGHT", plate, "RIGHT", -PLATE_PAD, 0)
  -- Words in place of the figures: "Pick a goal from the list above.", "Working it out...".
  frame.summary = plate:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
  frame.summary:SetPoint("TOPLEFT", PLATE_PAD, -PLATE_PAD)
  frame.summary:SetPoint("RIGHT", plate, "RIGHT", -PLATE_PAD, 0)
  frame.summary:SetHeight(PLATE_TOP - 2 * PLATE_PAD)
  frame.summary:SetJustifyH("LEFT")
  frame.summary:SetJustifyV("MIDDLE")
  frame.summary:SetWordWrap(true)
  -- Hovering the figures shows the full breakdown.
  local hover = CreateFrame("Frame", nil, plate)
  hover:SetPoint("TOPLEFT", 0, 0)
  hover:SetPoint("BOTTOMRIGHT", plate, "TOPRIGHT", 0, -PLATE_TOP)
  hover:EnableMouse(true)
  hover:SetScript("OnEnter", CostTooltip)
  hover:SetScript("OnLeave", function() GameTooltip:Hide() end)
  frame.costHover = hover

  local inset = ns.Sheet(frame)
  inset:SetPoint("TOPLEFT", 10, -32 - 2 * HEADER_ROW - PLATE_GAP - PLATE_H - PLATE_GAP)
  inset:SetPoint("BOTTOMRIGHT", -10, 34)
  frame.inset = inset

  local scroll = CreateFrame("ScrollFrame", nil, inset, "ScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 8, -8)
  scroll:SetPoint("BOTTOMRIGHT", -28, 8)
  local content = CreateFrame("Frame", nil, scroll)
  content:SetSize(ROW_WIDTH, 10)
  scroll:SetScrollChild(content)
  frame.content = content

  -- "Materials" and "Steps" each on a heading band (the Materials band carries the table's
  -- column names too).
  local function Band()
    local band = ns.Band(content)
    band:SetSize(ROW_WIDTH, BAND_H)
    band:Hide()
    return band
  end
  frame.matsBand, frame.stepsBand = Band(), Band()
  frame.matsTitle = content:CreateFontString(nil, "ARTWORK", "GameFontNormal")
  frame.matsTitle:SetJustifyH("LEFT")
  frame.matsTitle:SetText("Materials")
  frame.matsNote = content:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
  frame.matsNote:SetJustifyH("RIGHT")
  -- Beside the total, on the left: how old the auction prices are.
  frame.priceAge = content:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
  frame.priceAge:SetJustifyH("LEFT")
  frame.priceAge:Hide()
  -- Under the total: how much gold you're short, when you are.
  frame.matsShort = content:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
  frame.matsShort:SetJustifyH("RIGHT")
  frame.matsShort:SetWidth(ROW_WIDTH - 2 * PAD)
  frame.matsShort:SetWordWrap(true)
  frame.matsShort:Hide()
  -- Column headings for the materials table.
  local head = CreateFrame("Frame", nil, content)
  head:SetSize(ROW_WIDTH, 14)
  head.labels = {}
  for _, col in ipairs(MAT_COLS) do
    local fs = head:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetJustifyH("RIGHT")
    fs:SetWidth(col[4])
    fs:SetPoint("TOPRIGHT", head, "TOPRIGHT", col[3], -6)
    fs:SetText(col[2])
    head.labels[col[1]] = fs
  end
  head:Hide()
  frame.matsHead = head
  -- Shown under the materials when Auctionator isn't installed, so a low cost isn't mistaken
  -- for the whole cost.
  frame.noAuction = content:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
  frame.noAuction:SetJustifyH("LEFT")
  frame.noAuction:SetText("No Auctionator data: costs count vendor prices only.")
  frame.noAuction:Hide()
  frame.stepsTitle = content:CreateFontString(nil, "ARTWORK", "GameFontNormal")
  frame.stepsTitle:SetJustifyH("LEFT")
  frame.stepsTitle:SetText("Steps")

  -- Everything still to buy at the auction house, as one Auctionator shopping list.
  local okShop, shop = pcall(CreateFrame, "Button", nil, content, "SharedButtonSmallTemplate")
  if not okShop or not shop then shop = CreateFrame("Button", nil, content, "UIPanelButtonTemplate") end
  shop:SetText("Generate Auctionator shopping list")
  -- As wide as its words, with the template's padding.
  local label = shop.GetFontString and shop:GetFontString()
  local textWidth = label and label.GetStringWidth and label:GetStringWidth()
  shop:SetSize((type(textWidth) == "number" and textWidth > 0) and math.ceil(textWidth) + 24 or 220, 20)
  shop:SetScript("OnClick", function() ns.PlanShoppingList() end)
  shop:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Auction house shopping list")
    GameTooltip:AddLine("Puts everything this plan still needs from the auction house into Auctionator's "
      .. "\"Quartermaster\" shopping list, with how many of each. With the auction house open, it searches it too.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  shop:SetScript("OnLeave", function() GameTooltip:Hide() end)
  shop:Hide()
  frame.shop = shop

  -- The summary panel's bottom row: what becomes of what the leveling makes, three choices side
  -- by side, each with what the goal then nets, to compare (the user, 2026-12-04: "id like to
  -- compare selling crafts to a vendor vs. disenchanting crafts and selling on AH, too ... sell
  -- crafts to vendor should be default"). A click picks one: the plan stays the same (always the
  -- cheapest to buy), only the sell or disenchant steps and what comes back change.
  frame.modes = {}
  for i, mode in ipairs(ns.P.CRAFTS) do
    local b = CreateFrame("Button", nil, frame.plate)
    b.mode = mode
    b.back = b:CreateTexture(nil, "BACKGROUND")
    b.back:SetAllPoints()
    b.back:SetColorTexture(1, 1, 1, 0.04)
    b.lit = b:CreateTexture(nil, "BORDER")
    b.lit:SetAllPoints()
    b.lit:SetColorTexture(1, 0.82, 0, 0.16)
    b.name = b:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    b.name:SetPoint("TOP", 0, -4)
    b.name:SetText(MODES[mode].name)
    b.net = b:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    b.net:SetPoint("BOTTOM", 0, 4)
    b:SetScript("OnClick", function() ns.Run("planCrafts", ns.PlanSetCrafts, mode) end)
    b:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine(MODES[mode].title)
      GameTooltip:AddLine(MODES[mode].tip, 1, 1, 1, true)
      GameTooltip:AddLine("The figure is what this goal nets that way: the gold laid out less what comes back.", 0.7, 0.7, 0.7, true)
      GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    b:Hide()
    frame.modes[i] = b
  end

  local okButton, clear = pcall(CreateFrame, "Button", nil, frame, "SharedButtonSmallTemplate")
  if not okButton or not clear then clear = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate") end
  clear:SetSize(110, 22)
  clear:SetPoint("BOTTOMRIGHT", -12, 8)
  clear:SetText("Refresh")
  clear:SetScript("OnClick", function() ns.PlanRefresh() end)
  clear:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Refresh")
    GameTooltip:AddLine("Works the plan out again from what you have right now: your bags, bank, gold, skill, "
      .. "and the latest vendor and auction prices. It also happens by itself each time this window opens "
      .. "or you pick a goal.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  clear:SetScript("OnLeave", function() GameTooltip:Hide() end)
  frame.refresh = clear

  -- Steps done: a bar in Forever's art, and the count beside it.
  local barBack = frame:CreateTexture(nil, "ARTWORK")
  barBack:SetSize(110, 16)
  barBack:SetPoint("BOTTOMLEFT", 14, 11)
  ns.Capped(frame, "ARTWORK", barBack, ns.ART.barBack, 12, 16, 0, 0, 0, 0.6)
  local barFill = frame:CreateTexture(nil, "OVERLAY")
  barFill:SetHeight(8)
  barFill:SetPoint("LEFT", barBack, "LEFT", 5, 0)
  frame.progressBar = barFill
  frame.progress = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
  frame.progress:SetPoint("LEFT", barBack, "RIGHT", 8, 0)

  frame.hiddenByCode = true
  frame:Hide()
  frame.hiddenByCode = nil
  window = frame
  return frame
end

function Refresh()
  if not window or not window:IsShown() then return end
  local v = View()
  if not v then return end
  pcall(AutoList, v)
  local plan = v.plan
  if window.SetTitle then window:SetTitle(v.title or plan.title or "Plan") end
  -- The profession dropdown always shows which profession this is.
  if window.prof then
    window.prof:Show()
    local set = window.prof.OverrideText or window.prof.SetDefaultText or window.prof.SetText
    if set then pcall(set, window.prof, tostring(active or plan.profession or "Plan")) end
  end
  -- A goal dropdown for each goal picked, and one more under them to add another. Everything
  -- below moves down a row for each.
  local goalRows = 0
  local hasGoals = type(plan.targets) == "table" and #plan.targets > 0
  if hasGoals then
    local picked = PickedIds(plan)
    goalRows = math.min(#picked + ((plan.fixed or #picked == 0) and 0 or 1), MAX_GOALS)
    if goalRows < 1 then goalRows = 1 end
    for i = 1, goalRows do
      local dropdown = window.GoalDropdown(i)
      if dropdown then
        local t = picked[i] and Target(plan, picked[i])
        local label = t and GoalLabel(t, plan)
          or (i == 1 and (tostring(plan.profession or "Plan") .. ": pick a goal") or (GREY .. "Add another goal...|r"))
        local set = dropdown.OverrideText or dropdown.SetDefaultText or dropdown.SetText
        if set then pcall(set, dropdown, label) end
        dropdown:Show()
      end
      if window.counts[i] then window.counts[i].ShowCount(picked[i] and ns.PlanCount(i)) end
    end
  end
  for i = goalRows + 1, #window.goals do window.goals[i]:Hide() end
  for i, box in pairs(window.counts) do
    if not hasGoals or i > goalRows then box.ShowCount(nil) end
  end
  window.headerRows = goalRows
  local icon = ProfessionIcon(plan.profession)
  if window.SetPortraitToAsset then
    window:SetPortraitToAsset(icon)
  elseif window.GetPortrait then
    local portrait = window:GetPortrait()
    if portrait then portrait:SetTexture(icon) end
  end
  -- The summary panel: figures when the goal's plan is worked out, else words.
  local plate, parts = window.plate, CostParts(v)
  local top = 32 + (goalRows + 1) * HEADER_ROW + PLATE_GAP
  plate:ClearAllPoints()
  plate:SetPoint("TOPLEFT", 10, -top)
  plate:SetPoint("RIGHT", window, "RIGHT", -10, 0)
  plate:SetHeight(PLATE_H)
  plate.caption:SetShown(parts ~= nil)
  plate.big:SetShown(parts ~= nil)
  plate.haveCaption:SetShown(parts ~= nil)
  plate.have:SetShown(parts ~= nil)
  window.summary:SetShown(parts == nil)
  if parts then
    plate.caption:SetText(parts.caption)
    plate.big:SetText(parts.big)
    plate.have:SetText(parts.have)
    window.summary:SetText(parts.line)
  else
    window.summary:SetText(v.summary or "")
  end
  -- The three choices for what's made, the one in use lit, each with what the goal nets.
  local mode = ns.P.Crafts()
  local compare = v.ready and v.target and type(v.target.compare) == "table" and v.target.compare or nil
  local have = plate:GetWidth()
  local wide = ((type(have) == "number" and have > 0) and have or (WIDTH - 20)) - 2 * PLATE_PAD
  local each = (wide - 2 * MODE_GAP) / 3
  for i, b in ipairs(window.modes) do
    b:ClearAllPoints()
    b:SetPoint("TOPLEFT", plate, "TOPLEFT", PLATE_PAD + (i - 1) * (each + MODE_GAP), -PLATE_TOP - 4)
    b:SetSize(each, PLATE_ROW - 8)
    b:SetShown(hasGoals)
    b.lit:SetShown(b.mode == mode)
    b.name:SetText((b.mode == mode and "|cffffd100" or GREY) .. MODES[b.mode].name .. "|r")
    -- The one in use shows the header's own figure (what's left from here, fees included); the
    -- others are moved by the same amount, so the three compare like for like.
    local net = ns.PlanModeNet(compare, v.target and v.target.mode or mode, parts and parts.net, b.mode)
    b.net:SetText(net == nil and (GREY .. (parts and "..." or "") .. "|r")
      or (net > 0 and ("|cffff6060-" .. Money(net) .. "|r") or ("|cff40ff40+" .. Money(-net) .. "|r")))
  end
  if window.inset then
    window.inset:ClearAllPoints()
    window.inset:SetPoint("TOPLEFT", 10, -top - PLATE_H - PLATE_GAP)
    window.inset:SetPoint("BOTTOMRIGHT", -10, 34)
  end

  local current = CurrentStep(v)
  local y, used, done = 0, 0, 0
  local function row()
    used = used + 1
    local r = rows[used]
    if not r then
      r = NewRow(window.content)
      rows[used] = r
    end
    r:ClearAllPoints()
    r:SetPoint("TOPLEFT", 0, -y)
    r:Show()
    return r
  end

  -- Materials first: what you have, what the plan needs, and what the missing part costs.
  local mats = v.mats or {}
  if #mats > 0 then
    window.matsBand:ClearAllPoints()
    window.matsBand:SetPoint("TOPLEFT", 0, -y)
    window.matsBand:Show()
    window.matsTitle:ClearAllPoints()
    window.matsTitle:SetPoint("TOPLEFT", PAD + 4, -y - 5)
    window.matsTitle:Show()
    window.matsHead:ClearAllPoints()
    window.matsHead:SetPoint("TOPLEFT", 0, -y)
    window.matsHead:Show()
    y = y + BAND_H + 3
    local toBuy, unpriced = 0, false
    for _, mat in ipairs(mats) do
      local h, cost = LayoutMat(row(), mat)
      y = y + h + ROW_GAP
      toBuy = toBuy + cost
      if not mat.each and HasAuctionator() and Count(mat.item, true) < (mat.need or 0) then unpriced = true end
    end
    -- The total sits under the table, at the foot of the Cost column; under it, how much gold
    -- you're short, if you are.
    y = y + PAD
    window.matsNote:SetText(toBuy > 0 and (GOLD .. "about " .. Money(toBuy) .. " still to buy|r" .. (unpriced and " +" or ""))
      or (unpriced and (GREY .. "some have no price|r") or (GREEN .. "you have everything|r")))
    window.matsNote:ClearAllPoints()
    window.matsNote:SetPoint("TOPRIGHT", window.content, "TOPRIGHT", -PAD, -y)
    window.matsNote:Show()
    local age = PriceAgeText(mats)
    window.priceAge:SetShown(age ~= nil)
    if age then
      window.priceAge:SetText(age)
      window.priceAge:ClearAllPoints()
      window.priceAge:SetPoint("TOPLEFT", PAD, -y)
    end
    y = y + 14
    local short = ShortText(v)
    window.matsShort:SetShown(short ~= nil)
    if short then
      window.matsShort:SetText(short)
      window.matsShort:ClearAllPoints()
      window.matsShort:SetPoint("TOPRIGHT", window.content, "TOPRIGHT", -PAD, -y - 2)
      y = y + 2 + math.max(12, window.matsShort:GetStringHeight() or 12)
    end
    if window.noAuction then
      window.noAuction:ClearAllPoints()
      window.noAuction:SetPoint("TOPLEFT", PAD, -y - 2)
      window.noAuction:SetShown(not HasAuctionator())
      if not HasAuctionator() then y = y + 16 end
    end
    -- The shopping list button, centered under that, when there's anything to get at the auction house.
    local ahShort = HasAuctionator() and #ns.PlanShoppingItems() > 0
    if window.shop then
      window.shop:ClearAllPoints()
      window.shop:SetPoint("TOP", window.content, "TOP", 0, -y - GAP)
      window.shop:SetShown(ahShort)
      if ahShort then y = y + GAP + 20 end
    end
    y = y + GAP
    window.stepsBand:ClearAllPoints()
    window.stepsBand:SetPoint("TOPLEFT", 0, -y)
    window.stepsBand:Show()
    window.stepsTitle:ClearAllPoints()
    window.stepsTitle:SetPoint("TOPLEFT", PAD + 4, -y - 5)
    window.stepsTitle:Show()
    y = y + BAND_H + 3
  else
    window.matsBand:Hide()
    window.stepsBand:Hide()
    window.matsTitle:Hide()
    window.matsNote:Hide()
    window.matsShort:Hide()
    window.priceAge:Hide()
    if window.noAuction then window.noAuction:Hide() end
    if window.matsHead then window.matsHead:Hide() end
    window.stepsTitle:Hide()
  end

  for i, step in ipairs(v.steps) do
    y = y + LayoutStep(row(), i, step, current) + ROW_GAP
    if step.done then done = done + 1 end
  end
  for i = used + 1, #rows do rows[i]:Hide() end
  window.content:SetHeight(math.max(10, y + 8))
  -- "Working it out..." only when there's nothing worked out to show for the goal picked, or
  -- right after Refresh was pressed. Goals brought up to date behind the ones showing say nothing.
  local working = ns.Planner.Pending(plan) or (active and refreshing[active]) or false
  local behind = false
  for _, step in ipairs(v.steps or {}) do
    if Behind(step) then behind = true end
  end
  local share = #v.steps > 0 and done / #v.steps or 0
  window.progressBar:SetWidth(math.max(1, math.floor(100 * share + 0.5)))
  window.progressBar:SetShown(share > 0 and not working)
  window.progressBar:SetVertexColor(1, 1, 1)
  if share >= 1 then
    if ns.Art(window.progressBar, ns.ART.barWhite, nil, 1, 0.82, 0.2, 1) then window.progressBar:SetVertexColor(1, 0.82, 0.2) end
  else
    ns.Art(window.progressBar, ns.ART.barGreen, nil, 0.3, 0.8, 0.2, 1)
  end
  window.progress:SetText(working and "Working it out..." or (done .. " of " .. #v.steps .. " steps done"
    .. (behind and "   |cffff8040skill-ups behind: Refresh|r" or "")))
end

-- The plan shows the goals of the profession whose window you open (it never opens, closes or
-- moves the plan window: only the minimap button, /qm and the close button do).
local hooked = {}
local lastOpen -- the profession the profession window was last seen showing
local function OnHostHidden()
  lastOpen = nil
end

-- A "Plan" button on the profession window, top right (the user, 2026-11-28: "buttons to the
-- profession pages that'd open the profession guide addon ui to the right of it"). It's one more
-- way to open and close the plan by hand; the profession window itself still never does.
-- Built on the game's own small button, drawn above the profession window's own pieces so
-- nothing covers it, tinted blue with the addon's scroll icon so it reads as an addon's.
local function MakeToggle(host)
  if ns.planToggle or not (host and CreateFrame) then return end
  local ok, b = pcall(CreateFrame, "Button", "QuartermasterPlanToggle", host, "SharedButtonSmallTemplate")
  if not ok or not b then b = CreateFrame("Button", "QuartermasterPlanToggle", host, "UIPanelButtonTemplate") end
  ns.planToggle = b
  b:SetSize(64, 22)
  b:SetText("Plan")
  b:SetPoint("TOPRIGHT", host, "TOPRIGHT", -24, -38)
  local function tint(texture)
    if texture and texture.SetVertexColor then
      if texture.SetDesaturated then texture:SetDesaturated(true) end
      texture:SetVertexColor(0.35, 0.65, 1)
    end
  end
  pcall(function()
    for _, key in ipairs({ "Left", "Middle", "Right", "Center" }) do tint(b[key]) end
    for _, get in ipairs({ "GetNormalTexture", "GetPushedTexture", "GetDisabledTexture" }) do
      if b[get] then tint(b[get](b)) end
    end
  end)
  pcall(function()
    local icon = b:CreateTexture(nil, "OVERLAY")
    icon:SetSize(14, 14)
    icon:SetPoint("LEFT", b, "LEFT", 8, 0)
    icon:SetTexture([[Interface\Icons\INV_Scroll_03]])
    b.icon = icon
    local label = b.GetFontString and b:GetFontString()
    if label then
      label:ClearAllPoints()
      label:SetPoint("LEFT", icon, "RIGHT", 4, 0)
      if label.SetTextColor then label:SetTextColor(1, 1, 1) end
    end
  end)
  b:SetFrameStrata("HIGH")
  b:SetFrameLevel(50)
  b:SetScript("OnClick", function() ns.Run("planToggle", ns.PlanToggleFromProfession) end)
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Quartermaster plan")
    GameTooltip:AddLine("Click to open your plan for this profession beside this window, or to close it.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  b:Show()
end

local function HookHost()
  local host = Host()
  if host and not ns.planToggle then ns.Run("planToggle", MakeToggle, host) end
  if host and not hooked[host] and host.HookScript then
    hooked[host] = true
    pcall(host.HookScript, host, "OnHide", OnHostHidden)
    -- Some clients don't send the "profession window opened" event every time; the window
    -- showing is the surest sign.
    pcall(host.HookScript, host, "OnShow", function()
      if ns.PlanQueueFollow then ns.PlanQueueFollow() end
    end)
  end
end

local function Show()
  if not Plan() then return false end
  HookHost()
  local fresh = not window
  Build()
  if fresh or not window:IsShown() then Place() end
  window:Show()
  -- Each time it comes up, the goals are brought up to date with what you have now.
  Want()
  Refresh()
  return true
end

function ns.ShowPlan()
  return Show()
end

-- Puts the plan window right of the profession window, top edges level, and keeps that spot
-- like a dragged one (so it's still there after a /reload). Off the screen's edge, the game's
-- own clamping moves it back in.
local function Beside(host)
  if not (window and host) then return end
  window:ClearAllPoints()
  window:SetSize(WIDTH, HEIGHT)
  window:SetPoint("TOPLEFT", host, "TOPRIGHT", 4, 0)
  window.beside = true
  local ui = ns.db and ns.db.account.ui
  local left, top = window.GetLeft and window:GetLeft(), window.GetTop and window:GetTop()
  if ui and left and top and window.GetEffectiveScale and UIParent and UIParent.GetEffectiveScale then
    local scale = window:GetEffectiveScale() / UIParent:GetEffectiveScale()
    ui.planPos = { point = "TOPLEFT", x = ns.Round(left * scale, 1), y = ns.Round(top * scale - UIParent:GetHeight(), 1) }
    -- Fixed to the screen from here on, so it doesn't trail the profession window around.
    Place()
  end
end

-- The profession window's "Plan" button: opens the plan beside that window, on its profession;
-- brings it there when it's open somewhere else; closes it when it's already there.
function ns.PlanToggleFromProfession()
  local host = Host()
  if window and window:IsShown() and window.beside then
    window:Hide()
    return false
  end
  local name = OpenProfession()
  if name then ns.PlanShowProfession(name) end
  if not Show() then return false end
  Beside(host)
  return true
end

function ns.TogglePlan()
  if window and window:IsShown() then
    window:Hide()
    return false
  end
  return ns.ShowPlan()
end

-- When the profession window opens or switches profession, the plan shows that one's goals.
local followTries = 0
local FollowProfession
function FollowProfession()
  HookHost()
  local host = Host()
  local hostShown = host and host.IsShown and host:IsShown()
  local open = OpenProfession()
  if hostShown and not open then
    -- The window is open but the game hasn't said which profession it is yet. That takes a
    -- moment some of the time; look again shortly.
    if followTries < 20 then
      followTries = followTries + 1
      C_Timer.After(0.25, function() ns.Run("planFollow", FollowProfession) end)
    end
    return
  end
  followTries = 0
  if not open then
    lastOpen = nil
    return
  end
  if open ~= lastOpen then
    lastOpen = open
    if SetActive(open) and window and window:IsShown() then
      Want()
      Refresh()
    end
  end
  -- Otherwise the profession window hasn't changed: whatever you're browsing in the plan
  -- (another profession's goals, say) stays as it is.
end

-- What a goal nets one of the three ways, for its cell. `shown` is the way the plan showing was
-- worked out and `own` its header figure (what's left from here, fees included): that way
-- shows `own`, the others are moved by the same amount so the three compare like for like.
-- Lined up on the plan showing, not the choice just clicked: while a new choice is being worked
-- out the old plan is still up (the user saw Disenchant read -5g, the vendor plan's figure,
-- where it had said +12g).
function ns.PlanModeNet(compare, shown, own, mode)
  local net = compare and compare[mode]
  if not net then return nil end
  if own and compare[shown] then net = net + (own - compare[shown]) end
  return net
end

-- What becomes of what the leveling makes ("vendor", "disenchant", "keep"): saved for the
-- account. "vendor" and "disenchant" are one plan (the one that costs least after a vendor has
-- paid for what's made): between them only the step after each batch changes, and what comes
-- back. "keep" is the plan that lays out the least gold. Both are worked out once per goal.
function ns.PlanSetCrafts(mode)
  local ui = ns.db and ns.db.account.ui
  if not ui or not MODES[mode] or ns.P.Crafts() == mode then return end
  local cross = ns.P.RouteOf(ns.P.Crafts()) ~= ns.P.RouteOf(mode)
  ui.crafts = mode
  ui.sellCrafts = nil
  if not active then Plan() end
  if cross then
    -- Steps the window added for the other route (bank, auction stop, folded buys) go with it.
    for _, plan in pairs(ns.Planner.Plans()) do
      plan.bankSteps, plan.auctionSteps, plan.folds, plan.stops = nil, nil, nil, nil
    end
  end
  ns.MarkDirty("plan")
  ns.Planner.Switch(active)
  ForgetViews()
  Refresh()
  ns.PlanCheck()
end

-- Works the goals that are showing out again, from what you have right now.
function ns.PlanRefresh()
  if not active then Plan() end
  if active then
    refreshing[active] = true
    ns.Planner.Rebuild(active, true)
  end
  Refresh()
end

-- Called when a profession's goals, or a goal's plan, have been worked out.
function ns.PlanUpdated(profession, rebuilt)
  if rebuilt then refreshing[profession] = nil end
  ForgetViews()
  if profession == active then
    -- A dropdown left open would go on showing the goals as they were.
    if rebuilt then CloseDropdowns() end
  end
  Check()
end

----------------------------------------------------------------------
-- When to look
----------------------------------------------------------------------

for _, event in ipairs({ "BAG_UPDATE_DELAYED", "SKILL_LINES_CHANGED", "NEW_RECIPE_LEARNED",
  "TRADE_SKILL_LIST_UPDATE", "PLAYERBANKSLOTS_CHANGED", "MERCHANT_UPDATE", "PLAYER_MONEY",
  "CURRENCY_DISPLAY_UPDATE", "UPDATE_FACTION" }) do
  ns.On(event, function() if Plan() then ns.Later("planCheck", 1, Check) end end)
end
----------------------------------------------------------------------
-- Mail to disenchanter
----------------------------------------------------------------------
-- One button under the mailbox window (the user, 2026-12-06: "just give me a 'mail to
-- disenchanter' button"). A click mails what your plans say to disenchant, out of your bags, to
-- your disenchanter: 12 to a mail, one mail after another until they're gone, so it works as
-- often as your bags fill. Who that is isn't typed in: it's the character of yours on the same
-- ruleset and faction with the most Enchanting, unless you pick another (right-click: your
-- enchanters, or anyone by name). It shows while the Disenchant choice is in use and the
-- character at the mailbox isn't an enchanter itself.

local ENCHANTING = 333      -- the Enchanting skill line
local MAIL_WAIT = 8         -- seconds to wait for the game to say a mail went
local MAIL_MOST = 40        -- mails in one go, at most
local sending               -- the run under way: { to, label, set, sent, mails, skip }

local function HasEnchanting(c)
  local list = type(c) == "table" and type(c.professions) == "table" and c.professions.list
  for name, p in pairs(type(list) == "table" and list or {}) do
    if type(p) == "table" and (p.skillLine == ENCHANTING or (p.skillLine == nil and name == "Enchanting")) then
      return p.skill or 0
    end
  end
end

-- The name the mailbox takes for a recorded character: first name, the game's separator, surname.
local function MailName(info)
  if type(info) ~= "table" or type(info.name) ~= "string" or info.name == "" then return nil end
  local consts = Constants and Constants.CharacterNameSeparatorConsts
  local sep = consts and consts.CHARACTERNAME_SURNAME_SEPARATOR or " "
  if type(info.surname) == "string" and info.surname ~= "" then return info.name .. sep .. info.surname end
  return info.name
end

-- Which auction house (ruleset and faction) this character is on: the choice is kept per house.
local function House()
  local me = ns.Char()
  local info = me and type(me.info) == "table" and me.info or nil
  if info and info.ruleset and info.faction then return info.ruleset .. " " .. info.faction, info end
end

-- Your other characters that can be mailed (same ruleset and faction) and have Enchanting, the
-- most skilled first.
function ns.Disenchanters()
  local out = {}
  local house, mine = House()
  local me = ns.PlayerKey()
  if not (house and ns.db) then return out end
  for key, c in pairs(ns.db.chars) do
    local info = type(c) == "table" and c.own and type(c.info) == "table" and c.info or nil
    local skill = info and key ~= me and info.ruleset == mine.ruleset and info.faction == mine.faction and HasEnchanting(c)
    local name = skill and MailName(info)
    if name then out[#out + 1] = { key = key, name = name, label = ns.Pretty(key), skill = skill } end
  end
  table.sort(out, function(a, b)
    if a.skill ~= b.skill then return a.skill > b.skill end
    return a.key < b.key
  end)
  return out
end

-- Who gets them: the one you picked for this house, else your most skilled enchanter; nil when
-- there's nobody. { name = what the mailbox takes, label, own = one of your characters }
function ns.Disenchanter()
  local house = House()
  local ui = ns.db and ns.db.account.ui
  local pick = house and ui and type(ui.disenchanter) == "table" and ui.disenchanter[house] or nil
  local list = ns.Disenchanters()
  if type(pick) == "table" then
    if pick.key then
      for _, d in ipairs(list) do
        if d.key == pick.key then d.own = true return d end
      end
    elseif type(pick.name) == "string" and pick.name ~= "" then
      return { name = pick.name, label = pick.name }
    end
  end
  if list[1] then list[1].own = true end
  return list[1]
end

-- Picks who gets them: one of your enchanters by key, anyone by name, or nil for the addon's own
-- choice again.
function ns.SetDisenchanter(key, name)
  local house = House()
  local ui = ns.db and ns.db.account.ui
  if not (house and ui) then return end
  ui.disenchanter = type(ui.disenchanter) == "table" and ui.disenchanter or {}
  name = type(name) == "string" and name:match("^%s*(.-)%s*$") or nil
  if key then
    ui.disenchanter[house] = { key = key }
  elseif name and name ~= "" then
    ui.disenchanter[house] = { name = name }
  else
    ui.disenchanter[house] = nil
  end
  ns.MarkDirty("plan")
  if ns.PaintMailButton then ns.PaintMailButton() end
end

-- The items your plans say to disenchant: every "Disenchant N X" step of the goals picked.
local function DisenchantSet()
  local set = {}
  for _, plan in pairs(Plans() or {}) do
    if Valid(plan) then
      for _, step in ipairs(ViewOf(plan).steps) do
        if step.k == "sell" and step.how == "disenchant" and step.item then set[step.item] = true end
      end
    end
  end
  return set
end

-- The bag slots holding them (never a bound or a locked one), and how many of each item.
local function DisenchantSlots(set, skip)
  local slots, counts = {}, {}
  local C = C_Container
  if not (C and C.GetContainerNumSlots and C.GetContainerItemInfo) then return slots, counts end
  for bag = 0, NUM_BAG_SLOTS or 4 do
    for slot = 1, Try(C.GetContainerNumSlots, bag) or 0 do
      local info = Try(C.GetContainerItemInfo, bag, slot)
      local id = type(info) == "table" and info.itemID
      if id and set[id] and not info.isBound and not info.isLocked and not (skip and skip[bag .. ":" .. slot]) then
        local n = info.stackCount or 1
        slots[#slots + 1] = { bag = bag, slot = slot, item = id, n = n }
        counts[id] = (counts[id] or 0) + n
      end
    end
  end
  return slots, counts
end

-- What a click would send, in words: "34 Nightscape Headband, 2 Dusky Belt"; nil for nothing.
local function DisenchantWords(counts)
  local parts = {}
  for id, n in pairs(counts) do
    local name = (ns.P and ns.P.ItemName and ns.P.ItemName(id)) or ("item " .. id)
    parts[#parts + 1] = n .. " " .. tostring(name)
  end
  table.sort(parts)
  return #parts > 0 and table.concat(parts, ", ") or nil
end

local function MailboxOpen()
  return (MailFrame and MailFrame.IsShown and MailFrame:IsShown()) and true or false
end

local function StopSending(why)
  local run = sending
  sending = nil
  if not run then return end
  if ClearCursor then Try(ClearCursor) end
  if run.sent > 0 then
    ns.Print(("mailed %d item%s to %s to disenchant%s"):format(run.sent, run.sent == 1 and "" or "s", run.label,
      why and (". " .. why) or "."))
  elseif why then
    ns.Print(why)
  end
  if ns.PaintMailButton then ns.PaintMailButton() end
  ns.Later("planCheck", 1, Check)
end

-- Attaches the next 12 and sends them; the game's answer (MAIL_SEND_SUCCESS) starts the next mail.
local function SendMore()
  local run = sending
  if not run then return end
  if not MailboxOpen() then return StopSending("The mailbox closed before everything went.") end
  if run.mails >= MAIL_MOST then return StopSending("That's enough mails for one go: click again for the rest.") end
  local slots = DisenchantSlots(run.set, run.skip)
  if #slots == 0 then return StopSending() end
  local C = C_Container
  local most, n, count = ATTACHMENTS_MAX_SEND or 12, 0, 0
  if ClearCursor then Try(ClearCursor) end
  for _, s in ipairs(slots) do
    if n >= most then break end
    Try(C.PickupContainerItem, s.bag, s.slot)
    Try(ClickSendMailItemButton, n + 1)
    if CursorHasItem and Try(CursorHasItem) then
      -- The mailbox wouldn't take it: put it back and leave that slot alone.
      Try(ClearCursor)
      run.skip[s.bag .. ":" .. s.slot] = true
    else
      n, count = n + 1, count + s.n
    end
  end
  if n == 0 then return StopSending("The mailbox wouldn't take what's left.") end
  local postage = GetSendMailPrice and Try(GetSendMailPrice) or 0
  if type(postage) == "number" and (Try(GetMoney) or 0) < postage then
    if ClearSendMail then Try(ClearSendMail) end
    return StopSending("You don't have the postage (" .. Money(postage) .. ").")
  end
  run.batch, run.mails = count, run.mails + 1
  local mail = run.mails
  Try(SendMail, run.to, "de", "")
  -- Its own timer (ns.Later keeps one timer a key, which would cut a later mail's wait short).
  C_Timer.After(MAIL_WAIT, function()
    if sending == run and run.mails == mail and run.batch then
      if ClearSendMail then Try(ClearSendMail) end
      StopSending("The mailbox didn't answer: check the name (" .. run.to .. ").")
    end
  end)
end

-- The click: mails what your plans say to disenchant to your disenchanter.
function ns.MailToDisenchanter()
  if sending then return end
  local who = ns.Disenchanter()
  if not who then
    return ns.Print("none of your characters here has Enchanting yet. Right-click the button to name who gets them.")
  end
  if not MailboxOpen() then return ns.Print("open a mailbox first.") end
  if not (C_Container and C_Container.PickupContainerItem and ClickSendMailItemButton and SendMail) then
    return ns.Print("this client can't attach mail from an addon: send them yourself.")
  end
  local set = DisenchantSet()
  local slots = DisenchantSlots(set)
  if #slots == 0 then
    return ns.Print(next(set) and "nothing in your bags to send: your plan's disenchant items aren't made yet."
      or "nothing to send: no plan of yours has a Disenchant step.")
  end
  sending = { to = who.name, label = who.label, set = set, sent = 0, mails = 0, skip = {} }
  if ns.PaintMailButton then ns.PaintMailButton() end
  SendMore()
end
function ns.MailSending() return sending ~= nil end

ns.On("MAIL_SEND_SUCCESS", function()
  local run = sending
  if not (run and run.batch) then return end
  run.sent, run.batch = run.sent + run.batch, nil
  C_Timer.After(0.4, function() if sending == run then SendMore() end end)
end)
ns.On("MAIL_FAILED", function()
  local run = sending
  if not (run and run.batch) then return end
  run.batch = nil
  if ClearSendMail then Try(ClearSendMail) end
  StopSending("The game refused the mail to " .. run.to .. ": check the name.")
end)
ns.On("MAIL_CLOSED", function()
  if sending then StopSending("The mailbox closed before everything went.") end
end)

-- The right-click menu: who gets them.
local function DisenchanterMenu(owner)
  if not (MenuUtil and MenuUtil.CreateContextMenu) then return end
  MenuUtil.CreateContextMenu(owner, function(_, root)
    root:CreateTitle("Send to")
    local now = ns.Disenchanter()
    for _, d in ipairs(ns.Disenchanters()) do
      root:CreateRadio(d.label .. GREY .. "  Enchanting " .. tostring(d.skill) .. "|r",
        function() return now ~= nil and now.name == d.name end,
        function() ns.SetDisenchanter(d.key) end)
    end
    if now and not now.own then
      root:CreateRadio(now.label, function() return true end, function() end)
    end
    root:CreateButton("Someone else...", function()
      if StaticPopup_Show then StaticPopup_Show("QUARTERMASTER_DISENCHANTER") end
    end)
  end)
end

if StaticPopupDialogs then
  StaticPopupDialogs["QUARTERMASTER_DISENCHANTER"] = {
    text = "Who disenchants for you? Type the character's name as you would on a letter.",
    button1 = ACCEPT or "Accept", button2 = CANCEL or "Cancel",
    hasEditBox = true, maxLetters = 77, timeout = 0, whileDead = true, hideOnEscape = true,
    OnAccept = function(self)
      local box = self.EditBox or self.editBox
      ns.SetDisenchanter(nil, box and box:GetText() or nil)
    end,
    EditBoxOnEnterPressed = function(self)
      local parent = self:GetParent()
      ns.SetDisenchanter(nil, self:GetText())
      if parent and parent.Hide then parent:Hide() end
    end,
    EditBoxOnEscapePressed = function(self)
      local parent = self:GetParent()
      if parent and parent.Hide then parent:Hide() end
    end,
  }
end

-- Shows, words and dims the button for what's true now.
function ns.PaintMailButton()
  local b = ns.mailButton
  if not b then return end
  local use = ns.P and ns.P.Crafts and ns.P.Crafts() == "disenchant" and not HasEnchanting(ns.Char())
  b:SetShown(use and true or false)
  if not use then return end
  local who = ns.Disenchanter()
  b:SetText(sending and "Mailing..." or "Mail to disenchanter")
  b:SetWidth(math.max(150, ((b.GetTextWidth and b:GetTextWidth()) or 0) + 28))
  local _, counts = DisenchantSlots(DisenchantSet())
  b.words, b.who = DisenchantWords(counts), who
  if b.SetEnabled then b:SetEnabled(not sending) end
  if b.SetAlpha then b:SetAlpha((who and b.words and not sending) and 1 or 0.6) end
end

local function MakeMailButton()
  local host = MailFrame
  if ns.mailButton or not (host and CreateFrame) then return end
  local ok, b = pcall(CreateFrame, "Button", "QuartermasterMailButton", host, "SharedButtonSmallTemplate")
  if not ok or not b then b = CreateFrame("Button", "QuartermasterMailButton", host, "UIPanelButtonTemplate") end
  ns.mailButton = b
  b:SetSize(150, 22)
  b:SetText("Mail to disenchanter")
  -- Under the window, at the right: its own tabs hang under it at the left.
  b:SetPoint("TOPRIGHT", host, "BOTTOMRIGHT", -6, -1)
  b:SetFrameStrata("HIGH")
  b:SetFrameLevel(50)
  if b.RegisterForClicks then b:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
  b:SetScript("OnClick", function(self, button)
    if button == "RightButton" then
      ns.Run("mailMenu", DisenchanterMenu, self)
    else
      ns.Run("mailSend", ns.MailToDisenchanter)
    end
  end)
  b:SetScript("OnEnter", function(self)
    ns.PaintMailButton()
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Mail to disenchanter")
    if not self.who then
      GameTooltip:AddLine("None of your characters here has Enchanting yet.", 1, 0.5, 0.25, true)
    elseif self.words then
      GameTooltip:AddLine(("Sends %s to %s."):format(self.words, self.who.label), 1, 1, 1, true)
    else
      GameTooltip:AddLine(("Nothing in your bags to send to %s yet."):format(self.who.label), 1, 1, 1, true)
    end
    GameTooltip:AddLine("Right-click to pick who gets them.", 0.5, 0.5, 0.5, true)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

ns.On("MAIL_SHOW", function()
  ns.Run("mailButton", MakeMailButton)
  ns.Later("mailPaint", 0.2, ns.PaintMailButton)
end)
ns.On("BAG_UPDATE_DELAYED", function()
  if ns.mailButton and MailboxOpen() and not sending then ns.Later("mailPaint", 0.2, ns.PaintMailButton) end
end)

----------------------------------------------------------------------
-- The enchanting macro
----------------------------------------------------------------------

-- An enchant that goes on gear (Enchant Chest - Inferior Stamina) isn't made by pressing Create: it
-- needs an item to go on, and the profession window makes one at a time. So a character macro,
-- "QM Enchant", is kept on the next enchant step of the plan: cast it, put it on the item (the one
-- worn in that slot, else one in the bags that goes there), and confirm the game's question about
-- replacing the old enchant. One press an enchant; a second press confirms when the game asks
-- (2026-12-11, the user: "for object enchants, we need a macro to process enchanting items").
-- Rods, oils and wands are made like any other craft and don't use it.
local ENCHANT_MACRO = "QM Enchant"
local MACRO_ICON = 134400 -- the question mark: the macro shows the spell's icon (#showtooltip)
-- What the recipe's name says it goes on: the slot worn, and the kinds of item that go there.
local ENCHANT_SLOTS = {
  ["Chest"] = { 5, { INVTYPE_CHEST = true, INVTYPE_ROBE = true } },
  ["Bracer"] = { 9, { INVTYPE_WRIST = true } },
  ["Cloak"] = { 15, { INVTYPE_CLOAK = true } },
  ["Boots"] = { 8, { INVTYPE_FEET = true } },
  ["Gloves"] = { 10, { INVTYPE_HAND = true } },
  ["Shield"] = { 17, { INVTYPE_SHIELD = true } },
  ["2H Weapon"] = { 16, { INVTYPE_2HWEAPON = true } },
  ["Weapon"] = { 16, { INVTYPE_WEAPON = true, INVTYPE_WEAPONMAINHAND = true, INVTYPE_2HWEAPON = true,
    INVTYPE_WEAPONOFFHAND = true } },
}

-- The recipe's name, and what it goes on ({ slot, kinds }), for an enchant that goes on gear; nil else.
local function EnchantOf(step)
  if not (step and step.k == "craft" and step.spell) then return nil end
  local name = C_Spell and C_Spell.GetSpellName and Try(C_Spell.GetSpellName, step.spell)
  if type(name) ~= "string" then
    local ref = ns.P and ns.P.RecipeRef and ns.P.RecipeRef(step.spell)
    name = ref and ref.n or tostring(step.title or ""):gsub("^Craft ", "")
  end
  local where = type(name) == "string" and name:match("^Enchant (.-) %- ")
  local slot = where and ENCHANT_SLOTS[where]
  if not slot then return nil end
  return name, slot
end
ns.PlanEnchantOf = EnchantOf

-- What the enchant goes on: an ItemLocation for the piece worn there, else for one in the bags that
-- goes there; with its link. Nil when there's none.
local function EnchantTarget(slot)
  local IL = ItemLocation
  local worn = Try(GetInventoryItemID, "player", slot[1])
  if worn then
    local link = Try(GetInventoryItemLink, "player", slot[1])
    return IL and IL.CreateFromEquipmentSlot and IL:CreateFromEquipmentSlot(slot[1]), link or ("item " .. worn)
  end
  local C = C_Container
  for bag = 0, 5 do
    local n = C and C.GetContainerNumSlots and Try(C.GetContainerNumSlots, bag) or 0
    for s = 1, n do
      local info = C.GetContainerItemInfo and Try(C.GetContainerItemInfo, bag, s)
      local id = type(info) == "table" and info.itemID or nil
      local loc
      if id and C_Item and C_Item.GetItemInfoInstant then
        local _, _, _, equip = Try(C_Item.GetItemInfoInstant, id)
        loc = equip
      end
      if loc and slot[2][loc] then
        return IL and IL.CreateFromBagAndSlot and IL:CreateFromBagAndSlot(bag, s), info.hyperlink or ("item " .. id)
      end
    end
  end
end

-- The next enchant step of the plan showing that isn't done: (step, recipe name, what it goes on).
function ns.PlanNextEnchant()
  local v = View()
  for _, step in ipairs(v and v.steps or {}) do
    if not step.done then
      local name, slot = EnchantOf(step)
      if name then return step, name, slot end
    end
  end
end

-- On Forever an enchant is crafted on an item, as the profession window does it
-- (C_TradeSkillUI.CraftEnchant with the item's place); "/cast <recipe>" does nothing (2026-12-11,
-- the user, of the first macro: "the macro doesnt work"). So the macro clicks a hidden button of
-- ours, and the button does what the window's Create does for the next enchant step.
local enchantSaid -- the item last named in chat, so it's said once
local enchantAsked = 0 -- when we last started an enchant: the game's "replace the enchant?" after it is answered yes
local function EnchantNow()
  local step, name, slot = ns.PlanNextEnchant()
  if not step then ns.Print("no enchant step left in the plan.") return end
  local T = C_TradeSkillUI
  if not (T and T.CraftEnchant) then ns.Print("this client can't craft an enchant from an addon.") return end
  local where, target = EnchantTarget(slot)
  if not where then ns.Print("nothing to put " .. name .. " on: wear or carry an item for that slot.") return end
  local v = View()
  local plan = v and v.plan and v.plan.profession == "Enchanting" and v.plan or { profession = "Enchanting" }
  -- The Enchanting window must be open (the game crafts only there); the recipe is shown in it too.
  local host = _G.ProfessionsFrame or _G.TradeSkillFrame
  local open = host and host.IsShown and host:IsShown() and ns.PlanOpenProfession
    and ns.PlanOpenProfession() == plan.profession
  if open then SelectInProfessionWindow(plan, "recipe:" .. tostring(step.spell)) end
  if not open then
    if T.OpenRecipe then pcall(T.OpenRecipe, step.spell) end
    ns.Print("opening Enchanting. Press again to enchant.")
    return
  end
  if target ~= enchantSaid then
    enchantSaid = target
    ns.Print(("%s goes on %s (it replaces that item's enchant)."):format(name, tostring(target)))
  end
  enchantAsked = GetTime()
  local ok, err = pcall(T.CraftEnchant, step.spell, 1, nil, where)
  if not ok then enchantAsked = 0; ns.Print("the game refused the enchant: " .. tostring(err)) end
end
ns.PlanEnchantNow = EnchantNow

local enchantButton
local function EnchantButton()
  if not enchantButton then
    enchantButton = CreateFrame("Button", "QuartermasterEnchantButton", UIParent)
    enchantButton:Hide()
    enchantButton:RegisterForClicks("AnyUp", "AnyDown")
    -- Once a press, whether the game sends the macro's click as key down, key up or both.
    local last = 0
    enchantButton:SetScript("OnClick", function()
      local now = GetTime()
      if now - last < 0.4 then return end
      last = now
      EnchantNow()
    end)
  end
  return enchantButton
end
EnchantButton()

-- The game asks before replacing an enchant: answered yes when it's the enchant we just started.
ns.On("REPLACE_TRADESKILL_ENCHANT", function()
  if GetTime() - enchantAsked > 5 then return end
  enchantAsked = 0
  local I = C_Item
  if I and I.ReplaceTradeskillEnchant and pcall(I.ReplaceTradeskillEnchant) then
    C_Timer.After(0, function() Try(StaticPopup_Hide, "REPLACE_TRADESKILL_ENCHANT") end)
  end
end)

local function MacrosLoaded()
  local general, perChar = Try(GetNumMacros)
  return (general or 0) + (perChar or 0) > 0
end

local MACRO_BODY = "/click QuartermasterEnchantButton LeftButton"
-- Keeps "QM Enchant" (a click on our button), with the next enchant's icon. Made only once there is
-- one; out of combat only. Returns the macro's index, or nil (and why).
function ns.PlanEnchantMacro(make)
  if Try(InCombatLockdown) then return nil, "combat" end
  local step, name, slot = ns.PlanNextEnchant()
  local index = Try(GetMacroIndexByName, ENCHANT_MACRO) or 0
  if not step then return index > 0 and index or nil, "none" end
  if not MacrosLoaded() then return nil, "loading" end
  local icon = C_Spell and C_Spell.GetSpellTexture and Try(C_Spell.GetSpellTexture, step.spell)
  icon = type(icon) == "number" and icon or MACRO_ICON
  if index == 0 then
    if not make then return nil, "unmade" end
    pcall(CreateMacro, ENCHANT_MACRO, icon, MACRO_BODY, true)
    index = Try(GetMacroIndexByName, ENCHANT_MACRO) or 0
    if index == 0 then return nil, "full" end
  else
    local _, oldIcon, old = Try(GetMacroInfo, index)
    if old ~= MACRO_BODY or oldIcon ~= icon then pcall(EditMacro, index, ENCHANT_MACRO, icon, MACRO_BODY) end
  end
  return index, EnchantTarget(slot) and "ready" or "notarget"
end

-- A click on an enchant step does one enchant, as the macro does. The first time, the macro is made
-- and put on the cursor, for pressing again and again.
local function EnchantClick(plan, step)
  local had = (Try(GetMacroIndexByName, ENCHANT_MACRO) or 0) > 0
  if not had then
    local index, why = ns.PlanEnchantMacro(true)
    if why == "full" then
      ns.Print("couldn't make the " .. ENCHANT_MACRO .. " macro: your character macros may be full.")
    elseif index then
      Try(PickupMacro, index)
      ns.Print("the " .. ENCHANT_MACRO .. " macro is on your cursor: put it on an action bar and press it, once an"
        .. " enchant. It follows the plan's next enchant by itself.")
    end
  end
  EnchantNow()
end
ns.PlanEnchantClick = EnchantClick

for _, event in ipairs({ "BAG_UPDATE_DELAYED", "PLAYER_EQUIPMENT_CHANGED", "PLAYER_REGEN_ENABLED", "UPDATE_MACROS" }) do
  ns.On(event, function()
    -- Only a macro already made is kept up to date; it's made by a click on an enchant step.
    if (Try(GetMacroIndexByName, ENCHANT_MACRO) or 0) > 0 then ns.Later("enchantMacro", 0.5, ns.PlanEnchantMacro) end
  end)
end

ns.On("UNIT_SPELLCAST_SUCCEEDED", OnCraft)
ns.On("PLAYER_ENTERING_WORLD", function()
  ns.Later("planCheck", 5, Check)
  -- TomTom says when you reach (or remove) the arrow, and what its arrow points at.
  if HasTomTom() and TomTom.RegisterCallback and not ns.tomtomHooked then
    ns.tomtomHooked = pcall(TomTom.RegisterCallback, ns, "WaypointRemoved", function(_, uid)
      ns.PlanWaypointRemoved(uid)
    end)
    pcall(TomTom.RegisterCallback, ns, "ArrowTargetChanged", function(_, uid)
      ns.PlanArrowTarget(uid)
    end)
  end
end)
ns.On("PLAYER_LOGIN", function()
  -- Window positions saved by earlier versions aren't used any more.
  local ui = ns.db and ns.db.account.ui
  if ui then ui.plan, ui.planClosed, ui.planLayout, ui.toggle = nil, nil, nil, nil end
end)
-- Open when you last left it open: it comes back as it was, after a /reload or logging in.
local restored = false
ns.On("PLAYER_ENTERING_WORLD", function()
  if restored then return end
  restored = true
  local ui = ns.db and ns.db.account.ui
  if ui and ui.planOpen then
    C_Timer.After(1, function() ns.Run("planRestore", function() if not (window and window:IsShown()) then Show() end end) end)
  end
end)

-- The plan follows the profession window in and out of combat alike (it's an ordinary window),
-- so this doesn't wait for combat to end the way the recording does.
local followQueued = false
local function QueueFollow()
  if followQueued or not Plan() then return end
  followQueued = true
  C_Timer.After(0.15, function()
    followQueued = false
    followTries = 0
    ns.Run("planFollow", FollowProfession)
  end)
end
ns.PlanQueueFollow = QueueFollow
for _, event in ipairs({ "PLAYERBANKSLOTS_CHANGED", "BANKFRAME_OPENED", "BANKFRAME_CLOSED" }) do
  ns.On(event, function() ForgetViews() if Plan() then ns.Later("planCheck", 1, Check) end end)
end
for _, event in ipairs({ "TRADE_SKILL_SHOW", "TRADE_SKILL_DATA_SOURCE_CHANGED", "TRADE_SKILL_LIST_UPDATE",
  "TRADE_SKILL_DETAILS_UPDATE" }) do
  ns.On(event, QueueFollow)
end
-- The profession window exists only once the game has loaded it; hook it as soon as it does.
ns.On("ADDON_LOADED", function() if Host() then HookHost() end end)
ns.On("PLAYER_ENTERING_WORLD", function() if Host() then HookHost() end end)
ns.On("TRADE_SKILL_CLOSE", OnHostHidden)

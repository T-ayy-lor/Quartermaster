# Quartermaster

A profession companion for World of Warcraft: Forever. Pick a goal (a skill level, a recipe, a
gear upgrade) and it works out the cheapest way there from what you own, vendor and trainer
prices, and auction prices. The steps tick themselves off as you go.

**Version 1.4.0.**

## Requirements

- **Auctionator**: auction prices and the shopping list.
- **Questie** (with QuestieDB): where vendors and trainers are.
- **TomTom** (optional): arrows to each step, by flight master when that's quicker.

## Install

Download `Quartermaster-<version>.zip` from the
[Releases page](https://github.com/T-ayy-lor/Quartermaster/releases), unzip it into
`World of Warcraft/_forever_/Interface/AddOns/`, and restart the game.

## Use

1. Click the minimap button or type `/qm` to open the plan. It stays open, where you put it, until
   you close it (also across a `/reload`). Opening a profession window shows that profession's goals.
2. Pick a goal from the dropdown. Nothing is worked out until you do. Another dropdown appears
   under it to add a second goal, and so on: they're planned together, so nothing is bought twice.
3. At the auction house, buy what's missing from Auctionator's "Quartermaster" shopping list. It's
   made for you as soon as a goal is picked.
4. Work through the steps. Click a crafting step to craft it; click any other step to point
   the way.

`/qm`, the minimap button or the window's close button open and close it. The blue **Plan** button on the
profession window opens it right beside that window, on that profession, and closes it again. **Refresh** works the
plan out again.

The summary at the top shows the **net cost**: the gold you lay out less what the items you make while
leveling bring back. Three choices sit under it, each with what the goal nets that way, so you can compare:

- **Sell to a vendor** (the default): the recipes that cost least after a vendor has paid for what you make.
  Some crafts vendor for more than their materials cost, so this usually nets far less than it lays out.
- **Disenchant**: the same plan and the same spend, with a "Disenchant" step instead of "Sell" wherever the
  dust, essences and shards fetch more at the auction house than a vendor pays (from Wowhead's WoW Forever
  disenchant records). Switching between these two is instant and keeps your progress.
- **Keep them**: sell nothing, so the recipes that take the least gold to buy.

Both plans are worked out once when you pick a goal; a click then just shows the one you chose.

With **Disenchant** chosen on a character that isn't an enchanter, the mailbox window gets a **Mail to
disenchanter** button: one click mails what your plan says to disenchant, out of your bags, to your own
character on the same ruleset and faction with the most Enchanting. Right-click it to pick someone else.

Right-click a buy step, or a material, to plan **without buying any more of it**: what you hold is used and the
plan finds other recipes past the rest. Right-click the material again to allow it. A click on an enchant step
that goes on gear (Enchant Chest, Bracer, Cloak...) does that enchant on the piece you wear in that slot and makes
a **QM Enchant** macro: one enchant a press, with the Enchanting window open; it moves on to the plan's next
enchant by itself. Where a step sends you is always the nearest place that has it, whether you've been there or not.

Plans are worked out again by themselves only when something that can change the cheapest route does: new
auction prices, a recipe or rank learned, a vendor or trainer seen for the first time. Gold, bags and skill
points never do it, and a plan you've started stays as it is until you press **Refresh**.

Curious about a profession you don't have? Pick it under "Professions you haven't learned" in
the profession dropdown to see what any skill level would cost, starting from learning it.

Item tooltips also say how many you have on each of your characters (bags, bank, mail) that
could mail it to you: the same ruleset and faction. Banks and mail count from your last visit.

## Good to know

- Prices at a vendor you haven't opened are estimates, marked "about". A trainer's fee isn't
  counted until you've opened that trainer.
- Skill-up chances for yellow and green recipes, and what each Waylaid Crate takes and pays,
  are estimates.

## License

MIT (see `LICENSE`). Recipe data from LibProfessionDB by Pimptasty, MIT (see
`THIRD-PARTY-NOTICES.txt`). Trainer fees and where recipes come from are taken from
Wowhead's WoW Forever database (wowhead.com/forever).

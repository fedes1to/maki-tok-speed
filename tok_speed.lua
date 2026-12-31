-- Token speed in the status bar.
--   per response: tok/s = 1000 * output_tokens / (duration_ms - ttft_ms)
--   turn fallback: tok/s = 1000 * output_tokens / (turn wall time - tool time)
-- Per-session segment, updates when each response ends. Subagents (data.id)
-- are skipped. No streaming-delta event exists.
-- Color (built-in theme styles, no custom theme needed):
--   <50 red (status_retry_error), 50-100 orange (status_notice),
--   100-200 dim/comment (status_dim), 200+ comment/info (status_retry_info)
-- Note: status_dim and status_retry_info are both fg=comment in the bundled
-- themes, so the top two bands look the same grey.
local SEGMENT = "tok_speed"

local function now_ms()
  local sec, usec = maki.uv.gettimeofday()
  return sec * 1000 + math.floor(usec / 1000)
end

local function style_for(tps)
  if tps >= 200 then
    return "status_retry_info"
  end
  if tps >= 100 then
    return "status_dim"
  end
  if tps >= 50 then
    return "status_notice"
  end
  return "status_retry_error"
end

local function publish(session_id, tps)
  maki.ui.status_segment({
    id = SEGMENT,
    session = session_id,
    style = style_for(tps),
    text = string.format("%.1f tok/s", tps),
  })
end

local function clear(session_id)
  maki.ui.status_segment({ id = SEGMENT, session = session_id, remove = true })
end

local turns = {}

local function on_turn_start(data)
  turns[data.session_id] = { started = now_ms(), tool_ms = 0, open = {}, published = false }
end

local function on_tool_start(data)
  local turn = turns[data.session_id]
  if not turn or data.tool_id == nil or turn.open[data.tool_id] ~= nil then
    return
  end
  turn.open[data.tool_id] = now_ms()
end

local function on_tool_done(data)
  local turn = turns[data.session_id]
  if not turn or data.tool_id == nil then
    return
  end
  local started = turn.open[data.tool_id]
  if started == nil then
    return
  end
  turn.open[data.tool_id] = nil
  turn.tool_ms = turn.tool_ms + math.max(0, now_ms() - started)
end

local function on_turn_complete(data)
  if data.id then
    return
  end
  local turn = turns[data.session_id]
  local usage = data.usage or {}
  local out = usage.output_tokens or 0
  local dur = data.duration_ms or 0
  -- Generation time is the attempt minus time-to-first-token. When the host
  -- has no ttft (nothing was streamed), the whole attempt is the denominator.
  local gen = data.ttft_ms and (dur - data.ttft_ms) or dur
  if gen <= 0 then
    gen = dur
  end
  if out <= 0 or gen <= 0 then
    return
  end
  if turn then
    turn.published = true
  end
  publish(data.session_id, 1000 * out / gen)
end

local function on_turn_end(data)
  local turn = turns[data.session_id]
  if not turn then
    return
  end
  turns[data.session_id] = nil
  if turn.published then
    return
  end
  local usage = data.usage or {}
  local out = usage.output_tokens or 0
  local active = now_ms() - turn.started - turn.tool_ms
  if out <= 0 or active <= 0 then
    clear(data.session_id)
    return
  end
  publish(data.session_id, 1000 * out / active)
end

local function on_session_end(data)
  turns[data.session_id] = nil
  clear(data.session_id)
end

maki.api.create_autocmd({
  "TurnStart",
  "ToolStart",
  "ToolDone",
  "TurnComplete",
  "TurnEnd",
  "SessionEnd",
  "SessionReset",
}, {
  callback = function(ev)
    local data = ev.data or {}
    if ev.event == "TurnStart" then
      on_turn_start(data)
    elseif ev.event == "ToolStart" then
      on_tool_start(data)
    elseif ev.event == "ToolDone" then
      on_tool_done(data)
    elseif ev.event == "TurnComplete" then
      on_turn_complete(data)
    elseif ev.event == "TurnEnd" then
      on_turn_end(data)
    elseif ev.event == "SessionEnd" or ev.event == "SessionReset" then
      on_session_end(data)
    end
  end,
})

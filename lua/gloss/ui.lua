-- 显示层调度：按 config.display 选后端（float / virtual），并统一管关窗触发
-- （<Esc> 与光标移动）。两个后端接口一致：open(cfg)/set/append_error/close(state)。
local ESC = vim.keycode("<Esc>")
local ESC_NS = vim.api.nvim_create_namespace("gloss_dismiss")

local BACKENDS = {
  float = require("gloss.ui.float"),
  virtual = require("gloss.ui.virt"),
}

local M = {}

local active, active_be, cur_au = nil, nil, nil

local function pick()
  return BACKENDS[require("gloss.config").options.display] or BACKENDS.float
end

--- 打开显示（先关掉上一个，同一时刻只存在一个）。
--- @param cfg table { title, mode = "word"|"selection", buf, anchor_row, win }
--- @return table state 传给 set / append_error
function M.open(cfg)
  M.close()
  active_be = pick()
  active = active_be.open(cfg)
  local state = active

  -- <Esc> 关窗用 on_key 而不是挂映射：回调返回 nil 不吞键，<Esc> 原有行为
  -- （清搜索高亮、退出 visual…）照常发生。key 与 typed 都看：feedkeys / 映射
  -- 内部产生的 <Esc> typed 为空，只认 typed 会漏。
  -- 必须立即注册、不能延迟：缓存命中时 translate 同步就把译文显示完，若把注册拖到
  -- schedule，用户在同一个事件循环里按下的 <Esc> 就漏掉了（真实场景：翻同一个词
  -- 第二次是缓存命中，紧接着按 Esc 关不掉）。
  -- ignore_esc 吸收 init 为退出 visual 排进 typeahead 的那**一个** <Esc>——它是
  -- "退回 normal"不是"关窗"。用完即清，之后的 <Esc> 正常关窗。
  local ignore_esc = cfg.exit_visual
  vim.on_key(function(key, typed)
    if key == ESC or typed == ESC then
      if ignore_esc then
        ignore_esc = false
        return
      end
      vim.schedule(M.close) -- on_key 在按键处理途中触发，关窗要挪出去
    end
  end, ESC_NS)

  -- CursorMoved 仍延迟一个事件循环再注册：float 建窗那一刻会派发一次 CursorMoved，
  -- 立刻注册会被它自触发、窗口刚出现就消失。on_key 没这个问题（建窗不产生按键）。
  vim.schedule(function()
    if active ~= state then
      return -- 期间已被新的一次调用替换，别给旧的挂触发器
    end
    cur_au = vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "InsertEnter", "BufLeave" }, {
      once = true,
      callback = function()
        M.close()
      end,
    })
  end)
  return active
end

function M.set(state, text)
  if active_be then
    active_be.set(state, text)
  end
end

function M.append_error(state, msg)
  if active_be then
    active_be.append_error(state, msg)
  end
end

--- 关闭当前显示，并撤掉为它注册的 on_key 监听与 autocmd。可重复调用。
--- 撤监听不能省：显示若被 <Esc> 关掉，那个 once 的 autocmd 不会触发、会一直挂着，
--- 每开一次就多攒一个。
function M.close()
  vim.on_key(nil, ESC_NS)
  if cur_au then
    pcall(vim.api.nvim_del_autocmd, cur_au)
    cur_au = nil
  end
  if active and active_be then
    active_be.close(active)
  end
  active, active_be = nil, nil
end

return M

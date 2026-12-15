-- dap-ui/status.lua
-- 跨 UI 的"最近一次启动失败"记忆：失败状态要保留到下一次启动，而不是随会话关闭一起消失。
-- 状态本身从 core.snapshot() 派生（见 render.status_model），这里只存 snapshot 里没有的错误。
local M = {}

local failure = nil

---@param payload table|nil { stage, message }
function M.set_error(payload)
	if type(payload) ~= "table" then
		failure = nil
		return
	end
	local err = payload.err
	local msg = type(err) == "table" and (err.message or err.code)
		or tostring(err or payload.message or "unknown error")
	failure = { stage = payload.stage or "debug", message = tostring(msg) }
end

---@return table|nil { stage, message }
function M.error()
	return failure
end

function M.clear()
	failure = nil
end

return M

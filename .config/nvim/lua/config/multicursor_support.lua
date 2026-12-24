---判断当前 Neovim 是否支持原生多光标的逐光标跟随
return function()
  return vim.fn.exists('+follow') == 1
end

state({ q = "", cat = "all" })
local products = Data({
	id = "products",
	db = "DIR/shop.db",
	query = [[
  SELECT name, category, price FROM products
  WHERE name LIKE '%' || @q || '%' AND (@cat = 'all' OR category = @cat)
  ORDER BY name
]],
})
return {
	Heading("Products"),
	Row({
		Field({ bind = "q", label = "Search" }),
		Choice({ bind = "cat", options = "all, garden, tools", columns = 3 }),
	}),
	Value({ label = "found", of = #products }),
	Table({ of = products }),
}

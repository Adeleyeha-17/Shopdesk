export const options = (p) => (p && Array.isArray(p.options) ? p.options : []);
export const hasOptions = (p) => options(p).length > 0;

export const payPrice = (x) => (x.sale_price != null ? x.sale_price : x.price);
export const onSale = (x) => x.sale_price != null && x.sale_price < x.price;

export const optionWord = (p) => ((p && p.option_label) || 'Size').toLowerCase();

export function priceFrom(p) {
  const list = options(p);
  if (!list.length) return { price: payPrice(p), was: onSale(p) ? p.price : null, from: false };
  const prices = list.map(payPrice);
  const low = Math.min(...prices);
  const cheapest = list.find((o) => payPrice(o) === low);
  return {
    price: low,
    was: list.length === 1 && onSale(cheapest) ? cheapest.price : null,
    from: new Set(prices).size > 1,
    sale: list.some(onSale),
  };
}

export function withOptions(rows) {
  return (rows || []).map(({ product_options, ...p }) => ({
    ...p,
    options: (product_options || [])
      .slice()
      .sort((a, b) => a.sort_order - b.sort_order || String(a.created_at).localeCompare(String(b.created_at))),
  }));
}

export function lowStock(products) {
  const out = [];
  (products || [])
    .filter((p) => p.active)
    .forEach((p) => {
      if (hasOptions(p))
        options(p).forEach((o) => {
          if (o.stock <= p.low_at) out.push({ key: o.id, name: `${p.name} · ${o.name}`, stock: o.stock });
        });
      else if (p.stock <= p.low_at) out.push({ key: p.id, name: p.name, stock: p.stock });
    });
  return out;
}

export const mapLink = (lat, lng) => `https://www.google.com/maps/search/?api=1&query=${lat},${lng}`;
export const hasPin = (o) => o && o.delivery_lat != null && o.delivery_lng != null;

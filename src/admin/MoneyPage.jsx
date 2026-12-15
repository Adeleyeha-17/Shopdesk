// Admin > Payments & delivery: switch Pay online and ShopDesk Delivery (Shipbubble) on or off, pick the ways customers
// can pay online (Paystack, Monnify, Flutterwave: each pays the shop's share straight to its bank), see whether
// the keys are test or live and what is in the courier wallet, set the delivery margin and ShopDesk's fee, and see every
// delivery. ShopDesk Delivery orders are always paid online, so ShopDesk has the delivery money before it books a courier.
import React, { useCallback, useEffect, useState } from "react";
import { supabase } from "../lib/database.js";
import { money, shipStatus } from "../lib/moneyApi.js";
import { naira, toInt } from "../lib/money.js";
import { dayOf } from "../lib/dates.js";
import { errText } from "../lib/helpers.js";
import { WAYS } from "../shared/PayWays.jsx";

const keyText = (k) =>
  !k ? "Checking…" : !k.set ? "Not set" : k.mode === "live" ? "Live" : "Test";
const keyTone = (k) =>
  !k || !k.set ? "owe" : k.mode === "live" ? "paid" : "warn";
const GATEWAYS = Object.keys(WAYS);

function Switch({ id, on, title, sub, click }) {
  return (
    <div className="switch-row">
      <div className="switch-text">
        <strong id={id}>{title}</strong>
        <span className="sub">{sub}</span>
      </div>
      <span className="inv-state">{on ? "On" : "Off"}</span>
      <button
        type="button"
        role="switch"
        className="switch"
        aria-checked={on}
        aria-labelledby={id}
        onClick={click}
      >
        <span />
      </button>
    </div>
  );
}

export function MoneyPage({ say }) {
  const [d, setD] = useState(null);
  const [keys, setKeys] = useState(null);
  const [margin, setMargin] = useState("");
  const [service, setService] = useState("");
  const [err, setErr] = useState("");
  const [wants, setWants] = useState(null); // how many shops tapped "I want this"
  const [debts, setDebts] = useState([]); // refunds ShopDesk made that shops are paying back from their next sales
  const [refunds, setRefunds] = useState([]); // money going back to customers
  const [banks, setBanks] = useState(null); // each shop's bank account name, as the bank has it
  const [checking, setChecking] = useState(false);
  const load = useCallback(
    () =>
      supabase.rpc("admin_money").then(({ data, error }) => {
        if (error) setErr(errText(error));
        else {
          setErr("");
          setD(data);
          setMargin((m) =>
            m === "" ? String(data.settings.delivery_margin) : m,
          );
          setService((m) =>
            m === "" ? String(data.settings.online_service_fee) : m,
          );
        }
      }),
    [],
  );
  useEffect(() => {
    load();
    supabase
      .rpc("admin_feature_wants")
      .then(({ data, error }) => !error && setWants(data));
    supabase
      .rpc("admin_shop_debts")
      .then(({ data, error }) => !error && setDebts(data || []));
    supabase
      .rpc("admin_refunds")
      .then(({ data, error }) => !error && setRefunds(data || []));
    money("status")
      .then(setKeys)
      .catch((e) => setKeys({ error: e.message }));
  }, [load]);
  async function save(part, done) {
    const { error } = await supabase.rpc("admin_save_settings", { p: part });
    if (error) {
      setErr(errText(error));
      return;
    }
    say(done);
    load();
  }
  async function retry(x) {
    const { error } = await supabase.rpc("admin_retry_refund", { p_id: x.id });
    if (error) return setErr(errText(error));
    await money("refunds").catch(() => {});
    const { data } = await supabase.rpc("admin_refunds");
    setRefunds(data || []);
    say(`Tried ${x.code} again.`);
  }
  async function checkBanks() {
    setChecking(true);
    try {
      setBanks((await money("bankcheck")).shops);
    } catch (e) {
      setErr(e.message);
    }
    setChecking(false);
  }
  // the shop sent what it owes by transfer: type what came in
  async function gotTransfer(x) {
    const total = debts.filter((y) => y.shop_id === x.shop_id).reduce((t, y) => t + y.left, 0);
    const typed = window.prompt(`How much did ${x.shop} send? (owes ${naira(total)})`, String(total));
    if (typed == null) return;
    const amt = Math.round(Number(String(typed).replace(/[^0-9.]/g, "")));
    const { data, error } = await supabase.rpc("admin_debt_paid", { p_shop: x.shop_id, p_amount: amt });
    if (error) return setErr(errText(error));
    const fresh = await supabase.rpc("admin_shop_debts");
    setDebts(fresh.data || []);
    say(data > 0 ? `${x.shop} still owes ${naira(data)}.` : `${x.shop} owes nothing now.`);
  }
  async function forgive(x) {
    const { error } = await supabase.rpc("admin_forgive_debt", { p_id: x.id });
    if (error) return setErr(errText(error));
    setDebts((l) => l.filter((y) => y.id !== x.id));
    say(`${x.shop} owes nothing for that now.`);
  }
  // switch one way to pay online on or off; at least one stays on, and one with no keys can't come on
  function toggleWay(g) {
    const now = d.settings.pay_gateways || ["paystack"];
    const on = now.includes(g);
    const name = WAYS[g].name;
    if (on && now.length === 1) {
      setErr("Keep at least one way to pay on.");
      return;
    }
    if (!on && keys && keys[g] && !keys[g].set) {
      setErr(
        `Put the ${name} keys in Supabase first (Edge Functions, Secrets).`,
      );
      return;
    }
    setErr("");
    save(
      {
        pay_gateways: GATEWAYS.filter((x) => (x === g ? !on : now.includes(x))),
      },
      `${name} is ${on ? "off" : "on"}.`,
    );
  }
  const head = (
    <div className="page-head">
      <h1>Payments &amp; delivery</h1>
      <span className="sub">
        Customers paying online, and ShopDesk Delivery with Shipbubble.
      </span>
    </div>
  );
  if (!d)
    return (
      <>
        {head}
        {err ? <p className="err">{err}</p> : <p className="note">Loading…</p>}
      </>
    );
  const st = d.settings;
  const ships = d.shipments || [];
  const kept = ships.reduce((n, s) => n + (s.price - s.cost), 0);
  const wantText = (f) =>
    wants && wants[f]
      ? ` ${wants[f]} shop${wants[f] === 1 ? "" : "s"} want this.`
      : "";
  const ck = keys && keys.courier;
  const ways = st.pay_gateways || ["paystack"];
  const byWay = d.online.by_gateway || {};
  const testKeys = GATEWAYS.filter(
    (g) =>
      ways.includes(g) &&
      keys &&
      keys[g] &&
      keys[g].set &&
      keys[g].mode !== "live",
  );
  return (
    <>
      {head}
      <section className="panel">
        <Switch
          id="payOn"
          on={st.online_pay_on}
          title="Customers can pay online"
          sub={
            st.online_pay_on
              ? 'On: order pages show "Pay online" for every shop that picked its bank by name.'
              : "Off: customers pay shops by transfer only." +
                wantText("pay_online")
          }
          click={() =>
            save(
              { online_pay_on: !st.online_pay_on },
              st.online_pay_on ? "Pay online is off." : "Pay online is on.",
            )
          }
        />
        <Switch
          id="shipOn"
          on={st.delivery_on}
          title="ShopDesk Delivery"
          sub={
            st.delivery_on
              ? "On: every new delivery order goes with a courier the shop picks, and the customer pays it online."
              : "Off: shops deliver with their own riders, and customers pay them by transfer." +
                wantText("delivery")
          }
          click={() =>
            save(
              { delivery_on: !st.delivery_on },
              st.delivery_on
                ? "ShopDesk Delivery is off."
                : "ShopDesk Delivery is on.",
            )
          }
        />
      </section>
      <section className="panel">
        <div className="panel-head">
          <h3>Ways to pay online</h3>
        </div>
        <p className="note">
          Customers only choose bank app, card or the shop&apos;s account.
          ShopDesk uses the first company here that works and moves to the next
          if one is down. Each pays the shop&apos;s share straight to the
          shop&apos;s bank account. Test shops can use all of them.
        </p>
        {GATEWAYS.map((g) => {
          const k = keys && keys[g];
          const n = byWay[g] || 0;
          return (
            <Switch
              key={g}
              id={"way-" + g}
              on={ways.includes(g)}
              title={WAYS[g].name}
              sub={`${WAYS[g].what} · ${!k ? "checking keys" : !k.set ? "no keys yet" : k.mode === "live" ? "live keys" : "test keys"}${n ? ` · ${n} paid` : ""}`}
              click={() => toggleWay(g)}
            />
          );
        })}
      </section>
      {err && <p className="err">{err}</p>}
      {debts.length > 0 && (
        <section className="panel">
          <div className="panel-head">
            <h3>Shops owe back</h3>
          </div>
          <div className="list">
            {debts.map((x) => (
              <div className="row" key={x.id}>
                <span>
                  <strong>{x.shop}</strong> · {x.reason} · {dayOf(x.at)}
                  {x.reminded ? ` · reminded ${dayOf(x.reminded)}` : ""}
                </span>
                <span className="num">{naira(x.left)}</span>
                <button className="btn small ghost" onClick={() => gotTransfer(x)}>
                  Got a transfer
                </button>
                <button className="btn small ghost" onClick={() => forgive(x)}>
                  Forgive
                </button>
              </div>
            ))}
          </div>
        </section>
      )}
      <div className="grid2">
        <section className="panel">
          <div className="panel-head">
            <h3>Accounts</h3>
          </div>
          <div className="list">
            {GATEWAYS.map((g) => (
              <div className="row" key={g}>
                <span>{WAYS[g].name}</span>
                <span className={"chip " + keyTone(keys && keys[g])}>
                  {keyText(keys && keys[g])}
                </span>
              </div>
            ))}
            <div className="row">
              <span>Shipbubble</span>
              <span className={"chip " + keyTone(ck)}>{keyText(ck)}</span>
            </div>
            <div className="row">
              <span>Courier wallet</span>
              <span className="num">
                {ck && ck.balance != null
                  ? naira(ck.balance)
                  : ck && ck.set
                    ? "…"
                    : "None"}
              </span>
            </div>
          </div>
          {testKeys.length > 0 && (
            <p className="note">
              With test keys ({testKeys.map((g) => WAYS[g].name).join(", ")}),
              only test shops can pay that way. Mark one with Make test shop on
              its page.
            </p>
          )}
          {keys && keys.error && <p className="err">{keys.error}</p>}
          {ck && ck.error && <p className="err">{ck.error}</p>}
          <p className="note">
            Test keys: payments and bookings are pretend, nothing real is
            charged. Once each account is approved, put its live keys in
            Supabase (Edge Functions, Secrets): PAYSTACK_SECRET_KEY;
            MONNIFY_API_KEY, MONNIFY_SECRET_KEY and MONNIFY_CONTRACT_CODE;
            FLW_SECRET_KEY and FLW_WEBHOOK_HASH; SHIPBUBBLE_API_KEY. Top up the
            Shipbubble wallet before switching delivery on.
          </p>
        </section>
        <section className="panel">
          <div className="panel-head">
            <h3>Prices and fees</h3>
          </div>
          <div className="form2">
            <div className="field">
              <label htmlFor="margin">Added to each courier price (₦)</label>
              <input
                id="margin"
                inputMode="numeric"
                value={margin}
                onChange={(e) => setMargin(e.target.value)}
                placeholder="e.g. 200"
              />
            </div>
            <div className="field">
              <label htmlFor="service">
                ShopDesk fee on each online payment (₦)
              </label>
              <input
                id="service"
                inputMode="numeric"
                value={service}
                onChange={(e) => setService(e.target.value)}
                placeholder="e.g. 50"
              />
            </div>
            <div className="field">
              <label htmlFor="feeBy">The card or transfer fee is paid by</label>
              <select
                id="feeBy"
                value={st.paystack_fee_by}
                onChange={(e) =>
                  save({ paystack_fee_by: e.target.value }, "Saved.")
                }
              >
                <option value="customer">
                  The customer, added when they pay online
                </option>
                <option value="shop">The shop</option>
                <option value="shopdesk">
                  ShopDesk, when delivery is in it
                </option>
              </select>
            </div>
          </div>
          <p className="note">
            The customer pays the courier&apos;s price plus the first amount,
            rounded up to the next ₦50. A customer who pays online also pays
            ShopDesk&apos;s fee, on top of what they owe the shop. Both are
            ShopDesk&apos;s.
          </p>
          <div className="btns">
            <button
              className="btn small"
              onClick={() => {
                const n = toInt(margin);
                const f = toInt(service);
                if (n == null || n < 0 || n > 20000) {
                  setErr(
                    "Enter an amount from 0 to 20,000 added to courier prices.",
                  );
                  return;
                }
                if (f == null || f < 0 || f > 1000) {
                  setErr("Enter a ShopDesk fee from 0 to 1,000.");
                  return;
                }
                save({ delivery_margin: n, online_service_fee: f }, "Saved.");
              }}
            >
              Save
            </button>
          </div>
        </section>
      </div>
      <div className="tiles">
        <div className="tile">
          <span className="label">Paid online</span>
          <span className="big num">{naira(d.online.amount)}</span>
          <span className="sub">
            {d.online.count} payments
            {GATEWAYS.filter((g) => byWay[g]).length > 1
              ? " · " +
                GATEWAYS.filter((g) => byWay[g])
                  .map((g) => `${WAYS[g].name} ${byWay[g]}`)
                  .join(", ")
              : ""}
            {d.online.fees > 0
              ? ` · ${naira(d.online.fees)} card fees paid by customers`
              : ""}
          </span>
        </div>
        <div className="tile">
          <span className="label">Came to ShopDesk online</span>
          <span className="big num">
            {naira(d.online.delivery + d.online.service)}
          </span>
          <span className="sub">
            {naira(d.online.delivery)} delivery · {naira(d.online.service)}{" "}
            ShopDesk fees
          </span>
        </div>
        <div className="tile">
          <span className="label">Kept after couriers</span>
          <span className="big num">{naira(kept)}</span>
          <span className="sub">last {ships.length} deliveries</span>
        </div>
        <div className="tile">
          <span className="label">Deliveries</span>
          <span className="big num">{ships.length}</span>
          <span className="sub">
            {ships.filter((s) => /complet|deliver/.test(s.status)).length}{" "}
            delivered
          </span>
        </div>
      </div>
      <section className="panel flush">
        <div className="panel-head pad">
          <h3>Deliveries</h3>
        </div>
        {ships.length === 0 ? (
          <p className="note" style={{ padding: "0 20px 20px" }}>
            No ShopDesk Delivery bookings yet.
          </p>
        ) : (
          <div className="table-wrap">
            <table className="t">
              <thead>
                <tr>
                  <th>Order</th>
                  <th>Shop</th>
                  <th>Courier</th>
                  <th>Where it is</th>
                  <th className="r">Customer paid</th>
                  <th className="r">Courier cost</th>
                  <th>Booked</th>
                </tr>
              </thead>
              <tbody>
                {ships.map((s) => (
                  <tr key={s.order_id}>
                    <td className="ocode">
                      {s.tracking_url ? (
                        <a
                          href={s.tracking_url}
                          target="_blank"
                          rel="noopener noreferrer"
                        >
                          {s.code}
                        </a>
                      ) : (
                        s.code
                      )}
                    </td>
                    <td className="name">{s.shop}</td>
                    <td>{s.courier}</td>
                    <td>
                      <span
                        className={
                          "chip " +
                          (/complet|deliver/.test(s.status)
                            ? "paid"
                            : /cancel/.test(s.status)
                              ? "owe"
                              : "new")
                        }
                      >
                        {shipStatus(s.status)}
                      </span>
                    </td>
                    <td className="r num">{naira(s.price)}</td>
                    <td className="r num">{naira(s.cost)}</td>
                    <td>{dayOf(s.created_at)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
      <section className="panel flush">
        <div className="panel-head pad">
          <h3>Refunds</h3>
          <span className="sub">
            Sent back through the way the customer paid. A failed one needs
            money in your Flutterwave or Paystack balance: top it up, then try
            again.
          </span>
        </div>
        {refunds.length === 0 ? (
          <p className="note" style={{ padding: "0 20px 20px" }}>
            No refunds yet.
          </p>
        ) : (
          <div className="table-wrap">
            <table className="t">
              <thead>
                <tr>
                  <th>Order</th>
                  <th>Shop</th>
                  <th>Why</th>
                  <th className="r">Amount</th>
                  <th className="r">Shop pays back</th>
                  <th>Where it is</th>
                  <th>When</th>
                </tr>
              </thead>
              <tbody>
                {refunds.map((x) => (
                  <tr key={x.id}>
                    <td className="ocode">{x.code}</td>
                    <td className="name">{x.shop}</td>
                    <td>{x.reason}</td>
                    <td className="r num">{naira(x.amount)}</td>
                    <td className="r num">{naira(x.shop_part)}</td>
                    <td>
                      <span
                        className={
                          "chip " +
                          (x.status === "done"
                            ? "paid"
                            : x.status === "failed"
                              ? "owe"
                              : "new")
                        }
                        title={x.note || ""}
                      >
                        {x.status === "done"
                          ? "Sent"
                          : x.status === "failed"
                            ? "Failed"
                            : "Sending"}
                      </span>
                      {x.status === "failed" && (
                        <button className="linkbtn" onClick={() => retry(x)}>
                          Try again
                        </button>
                      )}
                    </td>
                    <td>{dayOf(x.created_at)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
      <section className="panel flush">
        <div className="panel-head pad">
          <h3>Shops' bank accounts</h3>
          <span className="sub">
            Asks the bank for the name on each shop's account and compares it
            with the name the shop gave and the name on its ID.
          </span>
        </div>
        <div className="btns" style={{ padding: "0 20px 16px" }}>
          <button
            className={"btn small" + (checking ? " busy" : "")}
            onClick={checkBanks}
            disabled={checking}
          >
            {checking ? "Checking…" : "Check every shop"}
          </button>
        </div>
        {banks && (
          <div className="table-wrap">
            <table className="t">
              <thead>
                <tr>
                  <th>Shop</th>
                  <th>Bank</th>
                  <th>Name at the bank</th>
                  <th>Name they gave</th>
                  <th>Name on ID</th>
                  <th>Result</th>
                </tr>
              </thead>
              <tbody>
                {[...banks]
                  .sort((a, b) => Number(a.ok) - Number(b.ok))
                  .map((x) => (
                    <tr key={x.id}>
                      <td className="name">{x.name}</td>
                      <td>
                        {x.bank} {x.account}
                      </td>
                      <td>{x.bank_name || "Not found"}</td>
                      <td>{x.saved || "–"}</td>
                      <td>{x.id_name || "–"}</td>
                      <td>
                        <span className={"chip " + (x.ok ? "paid" : "owe")}>
                          {x.ok
                            ? "Matches"
                            : x.bank_name
                              ? "Names differ"
                              : "Account not found"}
                        </span>
                      </td>
                    </tr>
                  ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </>
  );
}

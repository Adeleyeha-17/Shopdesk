import React, { useEffect, useState } from 'react';
import { supabase } from '../lib/database.js';
import { money, shipStatus } from '../lib/moneyApi.js';
import { atText } from '../lib/dates.js';
import { telLink } from '../lib/helpers.js';
import { Page } from '../shared/Page.jsx';
import { Skeleton } from '../shared/Skeleton.jsx';

export function TrackPage({ token }) {
  const [o, setO] = useState(undefined);
  const [sh, setSh] = useState(null);
  useEffect(() => {
    supabase.rpc('get_order_public', { p_token: token }).then(({ data }) => setO(data || null));
    money('track', { token })
      .then((r) => setSh(r.shipment || null))
      .catch(() => {});
  }, [token]);

  if (o === undefined)
    return (
      <Page title="Track order">
        <Skeleton kind="page" />
      </Page>
    );
  if (!o)
    return (
      <Page title="Track order">
        <div className="center">
          <h2>Order not found</h2>
          <p className="note">Check the link and try again.</p>
        </div>
      </Page>
    );

  const steps = (sh && sh.steps) || [];
  const rider = sh && sh.rider && (sh.rider.name || sh.rider.phone) ? sh.rider : null;
  return (
    <Page title="Track order">
      <section className="card track-head">
        <p className="pl-kicker">{o.shop.name}</p>
        <h2 className="track-code">{o.code}</h2>
        <p className="track-status">
          {!sh
            ? o.status === 'delivered'
              ? 'Delivered'
              : 'Not with a courier yet'
            : /^(pending|confirmed)$/.test(sh.status || 'pending')
              ? `${sh.courier} is coming to pick it up`
              : `${sh.courier} · ${shipStatus(sh.status)}`}
        </p>
      </section>
      {rider && (
        <section className="card">
          <div className="row">
            <div style={{ display: 'flex', flexDirection: 'column', gap: 2 }}>
              <strong>{rider.name || 'Your rider'}</strong>
              <span className="sub">{[sh.courier, rider.phone].filter(Boolean).join(' · ')}</span>
            </div>
            {rider.phone && (
              <a className="btn small" href={telLink(rider.phone)} style={{ textDecoration: 'none' }}>
                Call
              </a>
            )}
          </div>
        </section>
      )}
      {steps.length > 0 && (
        <section className="card">
          <h2>Progress</h2>
          <ol className="timeline">
            {[...steps].reverse().map((s, i) => (
              <li key={i} className={i === 0 ? 'now' : 'done'}>
                <strong>{s.status}</strong>
                {s.at && <span className="sub">{atText(s.at)}</span>}
              </li>
            ))}
          </ol>
        </section>
      )}
      <a className="btn ghost" href={'/o/' + token} style={{ textDecoration: 'none' }}>
        See the order
      </a>
    </Page>
  );
}

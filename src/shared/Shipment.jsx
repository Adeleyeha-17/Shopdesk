import React, { useCallback, useState } from 'react';
import { money, shipStatus } from '../lib/moneyApi.js';
import { atText } from '../lib/dates.js';
import { telLink } from '../lib/helpers.js';

export function useShipment({ order, token, initial }) {
  const [sh, setSh] = useState(initial || null);
  const [busy, setBusy] = useState(false);
  const refresh = useCallback(async () => {
    setBusy(true);
    try {
      const r = await money('track', order ? { order } : { token });
      if (r.shipment) setSh(r.shipment);
    } catch (e) {}
    setBusy(false);
  }, [order, token]);
  return [sh, setSh, refresh, busy];
}

const riderOf = (sh) => (sh.rider && (sh.rider.name || sh.rider.phone) ? sh.rider : null);

function TrackRow({ sh, token }) {
  const rider = riderOf(sh);
  return (
    <>
      {rider && (
        <div className="row">
          <span className="sub">
            <strong>{rider.name || 'Rider'}</strong>
            {rider.phone ? ' · ' + rider.phone : ''}
          </span>
          {rider.phone && (
            <a className="btn small" href={telLink(rider.phone)} style={{ textDecoration: 'none' }}>
              Call
            </a>
          )}
        </div>
      )}
      {token && (
        <a
          className="btn small ghost"
          href={'/track/' + token}
          style={{ textDecoration: 'none', alignSelf: 'flex-start' }}
        >
          Track order
        </a>
      )}
    </>
  );
}

export function CourierRider({ sh, token }) {
  const rider = riderOf(sh);
  return (
    <div className="step-box">
      <div className="row">
        <div className="who">
          <strong>{rider ? rider.name || 'Your rider' : sh.courier}</strong>
          {rider && <span className="sub">{[sh.courier, rider.phone].filter(Boolean).join(' · ')}</span>}
        </div>
        {rider && rider.phone && (
          <a className="btn small" href={telLink(rider.phone)} style={{ textDecoration: 'none' }}>
            Call
          </a>
        )}
      </div>
      {token && (
        <a
          className="btn small ghost"
          href={'/track/' + token}
          style={{ textDecoration: 'none', alignSelf: 'flex-start' }}
        >
          Track order
        </a>
      )}
    </div>
  );
}

export function ShipmentView({ sh, token }) {
  if (!sh) return null;
  const waiting = /^(pending|confirmed)$/.test(sh.status || 'pending');
  const last = (sh.steps || []).slice(-1)[0];
  return (
    <div className="ship">
      <strong className="ship-status">
        {waiting ? `${sh.courier} is coming to pick it up` : `${sh.courier} · ${shipStatus(sh.status)}`}
      </strong>
      {!waiting && last && last.at && (
        <span className="sub">
          {last.status} · {atText(last.at)}
        </span>
      )}
      <TrackRow sh={sh} token={token} />
    </div>
  );
}

import React, { useRef } from 'react';
import { navigate } from '../lib/helpers.js';
import { useCount, useLive, useUnread } from '../lib/alerts.js';
import { Toast, useToast } from '../shared/Toast.jsx';

export function useInbox(uid, { onAlert, quiet, open, title } = {}) {
  const unread = useUnread(uid, 'buyer');
  const [toast, say, close] = useToast();
  const ref = useRef();
  ref.current = { onAlert, quiet, open };
  const last = useRef('');
  useLive(uid, (n) => {
    unread.reload();
    if (ref.current.onAlert) ref.current.onAlert(n);
    if (!n || !['message', 'shop_message', 'shop_news'].includes(n.kind) || (ref.current.quiet && ref.current.quiet(n)))
      return;
    const key = n.order_id + '|' + n.body;
    if (key === last.current) return;
    last.current = key;
    setTimeout(() => (last.current = ''), 10000);
    say({
      title: n.title,
      text: n.body,
      action: {
        label: 'Open',
        run: () => {
          if (ref.current.open && ref.current.open(n)) return;
          navigate(n.url || '/orders');
        },
      },
    });
  });
  const shopCount = unread.list.filter((n) => n.kind === 'shop_message' || n.kind === 'shop_news').length;
  const cartCount = unread.list.filter((n) => n.kind === 'cart_reminder').length;
  const count = unread.list.length - shopCount - cartCount;
  useCount(count + shopCount + cartCount, title || 'ShopDesk');
  return { unread, count, shopCount, cartCount, toast, closeToast: close };
}

export function InboxToast({ inbox }) {
  return <Toast toast={inbox.toast} onClose={inbox.closeToast} low />;
}

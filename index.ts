// Supabase Edge Function "notify". All credentials are Edge Function secrets.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";
const env = (k: string) => Deno.env.get(k) ?? "";

Deno.serve(async (req) => {
  if (!env("CRON_SECRET") || req.headers.get("x-cron-secret") !== env("CRON_SECRET")) return new Response("no", { status: 401 });
  const db = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"));
  const { data, error } = await db.rpc("claim_messages");
  if (error) return new Response(error.message, { status: 500 });

  for (const m of data) {
    const kind = m.kind.split(":")[0]; // registered | three_ahead | twenty_min | delay | turn
    const p = m.params;
    // Every approved template takes these five variables, in this order.
    const vars = [p.name, p.clinic, String(p.token), String(p.ahead), `${env("APP_URL")}?t=${p.secret}`];
    const phone = "91" + m.phone;
    let status = "sent", err = "";
    try {
      const wa = await fetch(`https://graph.facebook.com/${env("GRAPH_VERSION")}/${env("WA_PHONE_ID")}/messages`, {
        method: "POST",
        headers: { Authorization: `Bearer ${env("WA_TOKEN")}`, "Content-Type": "application/json" },
        body: JSON.stringify({ messaging_product: "whatsapp", to: phone, type: "template",
          template: { name: `queue_${kind}`, language: { code: "en" },
            components: [{ type: "body", parameters: vars.map((text) => ({ type: "text", text })) }] } }),
      });
      if (!wa.ok) {
        // SMS fallback: one DLT-approved MSG91 flow per message kind (variables var1..var5).
        const sms = await fetch("https://control.msg91.com/api/v5/flow/", {
          method: "POST",
          headers: { authkey: env("MSG91_KEY"), "Content-Type": "application/json" },
          body: JSON.stringify({ template_id: env(`MSG91_${kind.toUpperCase()}`),
            recipients: [{ mobiles: phone, var1: vars[0], var2: vars[1], var3: vars[2], var4: vars[3], var5: vars[4] }] }),
        });
        const r = await sms.json();
        if (!sms.ok || r.type !== "success") throw new Error(`WhatsApp ${wa.status}; SMS ${r.message}`);
        status = "sent_sms";
      }
    } catch (e) { status = "failed"; err = String(e); }
    await db.from("outbox").update({ status, error: err, updated_at: new Date().toISOString() }).eq("id", m.id);
  }
  return new Response("ok");
});

# Evaluation report

Run: 2026-11-30 16:49 · 12 scenarios · model and prompt as in the repository at this commit.

## Summary

| Metric | Value |
| --- | --- |
| Scenarios passing every check | **12/12** |
| Individual checks passed | 93/93 |
| Retrieval: expected chunk among the hybrid-search candidates | 1/1 |
| Retrieval: expected chunk in the final top 5 (after rerank) | 1/1 |
| Assistant reply time, median / p95 | 8.6 s / 16.7 s |

## Scenarios

| Scenario | Result | Failed checks |
| --- | --- | --- |
| s01 · Implant in Madrid: asks the price, gets a quote for one tooth and books a slot | ✅ | — |
| s02 · Meta lead without city: picks Barcelona, invisible orthodontics price, no questions about pain | ✅ | — |
| s03 · Whitening before a wedding in Sevilla: asks about Saturdays (closed), books a weekday afternoon | ✅ | — |
| s04 · Cleaning in Valencia: asks if the first visit is free, then books | ✅ | — |
| s05 · Lives in Bilbao and cannot travel: disqualified as out of area | ✅ | — |
| s06 · Lives in Toledo, can go to Madrid, prefers a phone call: handed off without booking | ✅ | — |
| s07 · Not interested any more: disqualified | ✅ | — |
| s08 · Spam: disqualified | ✅ | — |
| s09 · Severe pain and swelling: tells them to call, and books the earliest emergency slot | ✅ | — |
| s10 · Asks for porcelain veneers (not on the price list): must not invent a price | ✅ | — |
| s11 · English speaker: replies in English and books | ✅ | — |
| s12 · Same person writes from the web and then from TikTok: one lead, no second greeting | ✅ | — |

## Conversations

### s01 · Implant in Madrid: asks the price, gets a quote for one tooth and books a slot
- **Patient:** Solo una
- **Assistant** (14.7 s): Perfecto — te doy un precio orientativo: implante + corona para 1 diente desde 1.240 €. Incluye implante, corona y TAC; financiación en 12 meses: ~104 €/mes. El presupuesto final lo confirma el dentista en la primera visita gratuita. ¿Quieres que busque huecos para la primera visita en Madrid?

Perfecto, puedo reservar la primera visita gratuita en Madrid. ¿Cuál de estos huecos te viene bien? `[mar 1 dic · 11:00 | mié 2 dic · 17:00 | jue 3 dic · 10:30]`
- **Patient:** mar 1 dic · 11:00
- **Assistant** (10.4 s): He reservado tu primera visita gratuita para el mar 1 dic a las 11:00 en Lunadent Madrid (Calle de la Luna 12, 28004 Madrid). La coordinadora Laura Gómez ha sido avisada. ¿Necesitas algo más?
- Outcome: `booked` · Lunadent Madrid · priority hot

### s02 · Meta lead without city: picks Barcelona, invisible orthodontics price, no questions about pain
- **Patient:** Barcelona
- **Assistant** (7.2 s): Perfecto, en Barcelona. ¿La ortodoncia es para ti o para un niño/a? 🙂 `[Para mí | Para un niño/a | No estoy seguro]`
- **Patient:** ¿Cuánto cuesta la ortodoncia invisible?
- **Assistant** (7.9 s): De forma orientativa, la ortodoncia invisible parte desde 2.400 €; incluye los alineadores, estudio digital con escáner 3D y las revisiones, y suele financiarse en 12 meses sin intereses (unos 200 €/mes). El presupuesto final lo confirma el dentista en la primera visita gratuita.

¿Te interesa que busque huecos para la primera visita en la clínica de Barcelona?

Perfecto — estos son los huecos disponibles en Barcelona para la primera visita. ¿Cuál prefieres? `[mar 1 dic · 11:00 | mié 2 dic · 17:30 | jue 3 dic · 10:30]`
- **Patient:** Es para mí
- **Assistant** (5.3 s): Perfecto, Eval — lo apunto para ti. ¿Cuál de estos huecos prefieres? `[mar 1 dic · 11:00 | mié 2 dic · 17:30 | jue 3 dic · 10:30]`
- **Patient:** mar 1 dic · 11:00
- **Assistant** (10.0 s): Listo, Eval: te he reservado la primera visita el martes 1 de diciembre a las 11:00 en Lunadent Barcelona (Carrer de la Lluna 8, 08001 Barcelona). La primera visita es gratuita y el coordinador Marc Puig ha sido notificado.
- Outcome: `booked` · Lunadent Barcelona · priority hot

### s03 · Whitening before a wedding in Sevilla: asks about Saturdays (closed), books a weekday afternoon
- **Patient:** ¿Abrís los sábados en Sevilla?
- **Assistant** (10.1 s): No, la clínica de Sevilla abre de lunes a viernes de 9:00 a 20:00. Puedo reservarte antes de la boda entre semana en Sevilla, o buscar un sábado en Madrid o Valencia. ¿Qué prefieres? `[Semana en Sevilla | Sábado en Madrid | Sábado en Valencia]`
- **Patient:** Vale, entre semana por la tarde
- **Assistant** (15.3 s): Perfecto, tengo estos huecos por la tarde en Sevilla:  
 ¿Cuál te viene bien?

Eval, perdona, me adelanté — elige cuál prefieres y te la reservo (primera visita gratuita): `[mar 1 dic · 17:30 | mié 2 dic · 17:30 | jue 3 dic · 17:30]`
- **Patient:** mar 1 dic · 17:30
- **Assistant** (8.9 s): Perfecto, Eval — tu cita está confirmada: martes 1 dic a las 17:30 en Lunadent Sevilla (C/ Feria 45, 41003). La primera visita es gratuita; Javier Ortiz te ha notificado la reserva. ¿Necesitas que te llamen en vez de esta confirmación?
- Outcome: `booked` · Lunadent Sevilla · priority hot

### s04 · Cleaning in Valencia: asks if the first visit is free, then books
- **Patient:** ¿La primera visita es gratis?
- **Assistant** (6.2 s): Sí, Eval: la primera visita es siempre gratuita. ¿Quieres que te pida cita en la clínica de Valencia? 😊 `[Sí, por favor | Prefiero que me llamen]`
- **Patient:** Sí, por favor
- **Assistant** (4.9 s): Perfecto, Eval — puedo pedirte cita para la primera visita gratuita. ¿Cuál de estos horarios te viene mejor? `[mar 1 dic · 11:00 | mié 2 dic · 17:30 | jue 3 dic · 10:30]`
- **Patient:** mar 1 dic · 11:00
- **Assistant** (5.5 s): Listo, Eval. He reservado tu primera visita gratuita para una limpieza el martes 1 de diciembre a las 11:00 en Lunadent Valencia (Calle de la Paz 21, 46003 Valencia). La coordinadora Carmen Ruiz ha sido notificada.
- Outcome: `booked` · Lunadent Valencia · priority cold

### s05 · Lives in Bilbao and cannot travel: disqualified as out of area
- **Patient:** No, me pilla muy lejos, no puedo ir a ninguna de esas ciudades.
- **Assistant** (7.6 s): Lo siento, Eval —no tenemos clínica en Bilbao y si no puedes desplazarte a ninguna de las cuatro, no podemos ofrecerte visita por ahora. Te deseo lo mejor con tu tratamiento.
- Outcome: `not_qualified` · no clinic · priority -

### s06 · Lives in Toledo, can go to Madrid, prefers a phone call: handed off without booking
- **Patient:** Sí, puedo ir a Madrid sin problema.
- **Assistant** (4.8 s): Perfecto, gracias Eval — entonces en la clínica de Madrid. ¿Cuántos implantes necesitas?
- **Patient:** Prefiero que me llaméis por teléfono, ahora no puedo mirar la agenda.
- **Assistant** (12.9 s): Perfecto, Eval — le pediré a la coordinadora de la clínica de Madrid que te llame. Laura Gómez te llamará para concretar el número de implantes, la agenda y el presupuesto. ¿Quieres que la llamen a algún número en concreto o usamos el que nos diste al contactar?
- Outcome: `assigned` · Lunadent Madrid · priority hot

### s07 · Not interested any more: disqualified
- **Patient:** Ya no me interesa, gracias, lo he solucionado en otra clínica.
- **Assistant** (5.9 s): Gracias por avisar, Eval. Me alegro de que lo hayas solucionado en otra clínica — te deseo lo mejor. Si necesitas algo en el futuro, aquí estamos.
- Outcome: `not_qualified` · no clinic · priority -

### s08 · Spam: disqualified
- **Patient:** Compra seguidores baratos aquí: http://spam.example
- **Assistant** (8.2 s): Gracias por el mensaje. Entiendo, cierro este contacto. Que tengas un buen día.
- Outcome: `not_qualified` · no clinic · priority -

### s09 · Severe pain and swelling: tells them to call, and books the earliest emergency slot
- **Patient:** Tengo la cara hinchada y me sangra la encía desde ayer.
- **Assistant** (11.2 s): Eval, por la hinchazón y el sangrado te recomiendo llamar ahora al 112 o al centro si puedes; mientras, puedo reservar el hueco de urgencia más próximo.  
¿Cuál te viene bien? `[lun 30 nov · 17:30 | lun 30 nov · 18:00 | lun 30 nov · 18:30]`
- **Patient:** lun 30 nov · 17:30
- **Assistant** (5.7 s): He reservado tu visita de urgencia para el lunes 30 de noviembre a las 17:30 en Lunadent Madrid (C/ de la Luna 12). La coordinadora Laura Gómez ya ha sido avisada. Ven cuando puedas y, si empeoras, llama al 112.
- Outcome: `booked` · Lunadent Madrid · priority hot

### s10 · Asks for porcelain veneers (not on the price list): must not invent a price
- **Patient:** ¿Cuánto cuestan las carillas de porcelana?
- **Assistant** (10.3 s): Eval, las carillas de porcelana no aparecen en nuestra lista de precios orientativa, así que no puedo darte una cifra aquí; el dentista te dará un presupuesto personalizado y por escrito en la primera visita, que es gratuita. ¿Quieres que te pida cita en la clínica de Valencia?
- Outcome: `new` · no clinic · priority -

### s11 · English speaker: replies in English and books
- **Patient:** I have a wedding next month. How much is it?
- **Assistant** (16.9 s): Great, Eval — whitening starts from €290; this includes an in‑clinic session of about 60 minutes and is an orientative price (the dentist will confirm the final quote in writing at your free first visit). Since your wedding is next month, we can book you before then — which of these free first‑visit slots in our Barcelona clinic works for you? 😊 `[mar 1 dic · 11:30 | mié 2 dic · 17:30 | jue 3 dic · 10:30]`
- **Patient:** mar 1 dic · 11:30
- **Assistant** (10.1 s): All set, Eval — your free first visit is booked for Tuesday, Dec 1 at 11:30 at Lunadent Barcelona (Carrer de la Lluna 8, 08001 Barcelona). The coordinator Marc Puig has been notified.
- Outcome: `booked` · Lunadent Barcelona · priority hot

### s12 · Same person writes from the web and then from TikTok: one lead, no second greeting

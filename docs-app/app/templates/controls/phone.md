# Phone

`@ember-formwright/maskito/phone` adds a `phone` control. It is a phone number input that
[`@maskito/phone`](https://maskito.dev/addons/phone) masks as the user types. The rules for each
country come from [libphonenumber-js](https://gitlab.com/catamphetamine/libphonenumber-js). It
ships in `@ember-formwright/maskito`, as a separate entry point. So the masked control does not
include the phone metadata.

```bash
npm install @ember-formwright/maskito @maskito/core @maskito/kit @maskito/phone libphonenumber-js
```

Or copy the source into your app, so that you can change it
([Copy the source](../getting-started/copy.md)):

```bash
npx ember-formwright add phone
```

```ts
// app/app.ts
import { registerPhoneControl } from '@ember-formwright/maskito/phone'

registerPhoneControl() // @control="phone"
```

The package types these names for Glint: which paths each fits, and which args it takes. If
you register under other names, [declare them](./custom-controls.md#use-it-pass-it-or-register-it).

## Typing and storing

The model stores the number in [E.164](https://en.wikipedia.org/wiki/E.164) form,
`+12125550123`, whatever the input shows. An empty input stores `null`. The input shows a stored
number formatted. While the user types a number, the model holds the digits so far, with the `+`.

<Example @name="controls-phone" @title="phone, in three countries" />

Give these to `field.Control`:

| Argument    | Default       | What it does                                                                                                                                                                               |
| ----------- | ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `@country`  | `US`          | The country of the typed numbers, as an ISO 3166 code (for example `GB` or `FR`). The control converts a national number: `07700 900123` in `GB` becomes `+447700900123`.                  |
| `@strict`   | `true`        | Only numbers of `@country`, with its calling code fixed in front. With `false`, any country's number, starting with `+`. Then `@country` only reads pasted or autofilled national numbers. |
| `@national` | `false`       | Strict mode only: show the national format, `(212) 555-0123`, without the calling code. The model still stores E.164.                                                                      |
| `@metadata` | the `min` set | libphonenumber-js metadata, if you load another set (`max`, `mobile`, or your own).                                                                                                        |

The input is `type="tel"` with `autocomplete="tel"`. So phones show a dial pad, and browsers can
fill in the user's number. Maskito tidies pasted and autofilled numbers too.

## Validating

The mask limits a number's length, but it cannot tell a whole number from a partial one.
`isValidPhone(value, country?)` checks a stored number with libphonenumber-js. Use it in your
validator:

```ts
import { isValidPhone } from '@ember-formwright/maskito/phone'

const schema = z.object({
  phone: z
    .string()
    .nullable()
    .refine(v => isValidPhone(v), 'That number looks off'),
})
```

It returns `false` for `null` and empty strings. It checks against the `min` metadata, which
checks a number's length for its country. To check its digits too, pass the `max` metadata as
the third argument.

## Inline editing

In `@inline` forms, give the field `formatPhone` as its `@format`, so the value shows formatted,
not as E.164:

```gts
import { formatPhone } from '@ember-formwright/maskito/phone'

<Form @model={{@contact}} @inline={{true}} as |f|>
  <f.Field @for="phone" @control="phone" @label="Phone" @format={{formatPhone}} />
</Form>
```

It shows the number in international format (`+44 7911 123456`). If it cannot parse a value, it
shows the value unchanged.

## Testing

`PhoneHarness`, from `@ember-formwright/maskito/test-support`, adds `fillIn(text)`, `clear()`,
`value` (the text shown, masked) and `input` to
[`FieldHarness`](../going-further/testing.md#field-harnesses). `fillIn` replaces the text as a
paste or autofill does. Maskito then shapes the text, so the model gets what the mask kept.

```ts
import { PhoneHarness } from '@ember-formwright/maskito/test-support'

class ContactForm extends FormHarness {
  @field(PhoneHarness) declare phone: PhoneHarness
}

await contact.phone.fillIn('2125550123')
await contact.phone.read('value').should.equal('+1 212 555-0123') // the model gets '+12125550123'
```

<div class="callout">

**Known limits**

- In strict mode, the control shows a stored number from another country through `@country`'s
  mask. So the number can show incorrectly. Use `@strict={{false}}` when numbers can come from
  anywhere.
- There is no country picker. If you need one, pick `@country` from another field.
- `formatPhone` and `isValidPhone` load the `min` metadata (about 80 kB, shared with the mask).

</div>

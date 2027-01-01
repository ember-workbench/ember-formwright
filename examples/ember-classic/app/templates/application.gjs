import { Form } from '@ember-formwright/ember'

const user = { name: '', email: '' }
function requireEmail(m) {
  return m.email ? {} : { email: ['Email is required'] }
}

<template>
  <h1>Formwright in a classic app</h1>
  <Form @model={{user}} @name="signup" @validator={{requireEmail}} as |f|>
    <f.Field @for="name" @label="Name" />
    <f.Field @for="email" @control="email" @label="Email" />
    <f.Submit />
  </Form>
</template>

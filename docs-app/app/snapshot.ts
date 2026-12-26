/** The names of the getters of a class: `@tracked` fields are getters too. */
function getterNames(proto: object): string[] {
  return Object.entries(Object.getOwnPropertyDescriptors(proto))
    .filter(([, descriptor]) => descriptor.get)
    .map(([key]) => key)
}

/** The fields of an object: its own, then the getters up the prototype chain. */
function fieldsOf(value: object): Set<string> {
  const fields = new Set(Object.keys(value))
  let proto = Object.getPrototypeOf(value)
  while (proto && proto !== Object.prototype) {
    for (const key of getterNames(proto)) if (!(key in Object.prototype)) fields.add(key)
    proto = Object.getPrototypeOf(proto)
  }
  return fields
}

/**
 * A plain-data copy of a model for the "model, live" panel. `@tracked` fields are accessors on
 * the prototype, which JSON.stringify skips, so getters up the prototype chain are read too.
 */
export function snapshot(value: unknown, parents = new WeakSet<object>()): unknown {
  if (value === null || typeof value !== 'object') return value
  if (value instanceof String) return value.valueOf() // real-enums members
  if (value instanceof Date) return value.toISOString()
  if (parents.has(value)) return '[circular]'
  parents.add(value)
  let copy: unknown[] | Record<string, unknown>
  if (Array.isArray(value)) {
    copy = value.map(v => snapshot(v, parents))
  } else {
    copy = {}
    for (const key of fieldsOf(value)) copy[key] = snapshot((value as any)[key], parents)
  }
  // An object in two places is not circular: only its parents count.
  parents.delete(value)
  return copy
}

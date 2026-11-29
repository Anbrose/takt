import type { FastifyInstance } from 'fastify';
import { routes } from '@takt/contract';
import { route, type ResolveOwner } from '../http.ts';
import type { Fx } from '../services/fx.ts';

export function fxRoutes(app: FastifyInstance, fx: Fx, owner: ResolveOwner) {
  route(app, owner, routes.getRates, async ({ query }) => fx.rates(query.base));
}

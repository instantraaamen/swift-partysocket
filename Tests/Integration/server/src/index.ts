import { routePartykitRequest, Server } from "partyserver";
import type { Connection } from "partyserver";

type Env = { Main: DurableObjectNamespace<Main> };

// Greets every connection with what the server saw, echoes messages back, and closes the
// connection when asked to, so that the client's reconnection can be observed.
export class Main extends Server<Env> {
  onConnect(connection: Connection) {
    connection.send(JSON.stringify({ type: "hello", id: connection.id, room: this.name }));
  }

  onMessage(connection: Connection, message: string | ArrayBuffer) {
    if (message === "close") {
      connection.close(4000, "asked to close");
      return;
    }
    connection.send(message);
  }

  onRequest(request: Request) {
    return Response.json({ room: this.name, method: request.method });
  }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    return (await routePartykitRequest(request, env)) ?? new Response("Not Found", { status: 404 });
  }
} satisfies ExportedHandler<Env>;

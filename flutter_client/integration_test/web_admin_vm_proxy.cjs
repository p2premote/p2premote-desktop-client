const http = require('node:http');
const net = require('node:net');

// Relay a VM-only browser to the service's SSH-forwarded loopback listener.
const targetPort = Number(process.argv[2] || 48084);
const listenPort = Number(process.argv[3] || 48086);
const server = http.createServer((request, response) => {
  const upstream = http.request({ host: '127.0.0.1', port: targetPort,
    method: request.method, path: request.url, headers: request.headers }, result => {
    response.writeHead(result.statusCode, result.headers);
    result.pipe(response);
  });
  upstream.on('error', () => { response.writeHead(502); response.end(); });
  request.pipe(upstream);
});
server.on('upgrade', (request, socket, head) => {
  const upstream = net.connect(targetPort, '127.0.0.1', () => {
    upstream.write(`${request.method} ${request.url} HTTP/${request.httpVersion}\r\n`);
    for (let i = 0; i < request.rawHeaders.length; i += 2) {
      upstream.write(`${request.rawHeaders[i]}: ${request.rawHeaders[i + 1]}\r\n`);
    }
    upstream.write('\r\n');
    if (head.length) upstream.write(head);
    socket.pipe(upstream).pipe(socket);
  });
  upstream.on('error', () => socket.destroy());
  socket.on('error', () => upstream.destroy());
  socket.on('close', () => upstream.destroy());
});
server.listen(listenPort, '0.0.0.0', () => console.log(`VM Web relay listening on ${listenPort}`));

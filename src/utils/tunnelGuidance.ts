import type { TunnelJobStatus } from '../types/api'

export function showNetworkHelp(job?: TunnelJobStatus | null): boolean {
  return Boolean(job && ['running', 'waiting', 'failed'].includes(job.state)
    && (job.network_help_available || (job.state === 'failed'
      && job.symmetric_nat_help_recommended && !job.tcp_retry_recommended)))
}

export function showCollisionHint(job?: TunnelJobStatus | null): boolean {
  return job?.state === 'running' && Boolean(job.port_collision)
}

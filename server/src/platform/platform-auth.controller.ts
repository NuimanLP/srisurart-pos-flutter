import { BadRequestException, Body, Controller, HttpCode, HttpStatus, Post, Req } from '@nestjs/common';
import type { Request } from 'express';
import { PlatformAuthService } from './platform-auth.service.js';
import { clientIp } from '../common/client-ip.js';

@Controller('platform/auth')
export class PlatformAuthController {
  constructor(private readonly authService: PlatformAuthService) {}

  @Post('token')
  @HttpCode(HttpStatus.OK)
  async login(
    @Body() body: { username?: unknown; password?: unknown } | undefined,
    @Req() req: Request,
  ) {
    const { username, password } = body ?? {};
    if (typeof username !== 'string' || typeof password !== 'string' || !username || !password) {
      throw new BadRequestException('Username and password are required');
    }
    const ip = clientIp(req) ?? undefined;
    return this.authService.login(username, password, ip);
  }
}

import { Module } from '@nestjs/common';
import { ProductsModule } from '../products/products.module.js';
import { AiController } from './ai.controller.js';
import { ProductSuggestionService } from './product-suggestion.service.js';

@Module({
  imports: [ProductsModule],
  controllers: [AiController],
  providers: [ProductSuggestionService],
})
export class AiModule {}

import { DataSource } from 'typeorm';
import { InitialSchema1788652800000 } from './migrations/1788652800000-InitialSchema.js';
import { RowLevelSecurity1788652800001 } from './migrations/1788652800001-RowLevelSecurity.js';
import { AuthSecurityDefinerAndAuditFix1788652800002 } from './migrations/1788652800002-AuthSecurityDefinerAndAuditFix.js';
import { MovementsVoidType1788652800003 } from './migrations/1788652800003-MovementsVoidType.js';
import { ReturnItemsCostAtSale1788652800004 } from './migrations/1788652800004-ReturnItemsCostAtSale.js';
import { CreditPaymentsMethodAndShift1788652800005 } from './migrations/1788652800005-CreditPaymentsMethodAndShift.js';
import { ReturnsShiftIndex1788652800006 } from './migrations/1788652800006-ReturnsShiftIndex.js';
import { ProductsPartNoCaseInsensitive1788652800007 } from './migrations/1788652800007-ProductsPartNoCaseInsensitive.js';
import { AppRoleTransactionCeiling1788652802131 } from './migrations/1788652802131-AppRoleTransactionCeiling.js';
import { ImportJobs1788652802200 } from './migrations/1788652802200-ImportJobs.js';
import { SingleOwnerRole1788652803001 } from './migrations/1788652803001-SingleOwnerRole.js';
import { OwnerReviewItems1788652803002 } from './migrations/1788652803002-OwnerReviewItems.js';
import { SyncPushColumns1788652803003 } from './migrations/1788652803003-SyncPushColumns.js';
import { CustomersMechanicsSyncIndex1788652804000 } from './migrations/1788652804000-CustomersMechanicsSyncIndex.js';
import { AuditLogAppendOnly1788652804100 } from './migrations/1788652804100-AuditLogAppendOnly.js';
import { OwnerReviewItemsFixes1788652804200 } from './migrations/1788652804200-OwnerReviewItemsFixes.js';
import { ProductsSyncIndex1788652804300 } from './migrations/1788652804300-ProductsSyncIndex.js';
import { ReviewItemReceiptRenumbered1788652804400 } from './migrations/1788652804400-ReviewItemReceiptRenumbered.js';
import { OwnerTempPassword1788652804500 } from './migrations/1788652804500-OwnerTempPassword.js';
import { PlatformAdminPasswordChangedAt1788652804600 } from './migrations/1788652804600-PlatformAdminPasswordChangedAt.js';
import { ReviewItemQuoteConflict1788652804700 } from './migrations/1788652804700-ReviewItemQuoteConflict.js';
import { ReviewItemDrawerOverdrawnOffline1788652804800 } from './migrations/1788652804800-ReviewItemDrawerOverdrawnOffline.js';
import { EntityIdsToUuid1788652804900 } from './migrations/1788652804900-EntityIdsToUuid.js';
import { PaymentAccounts1788652805000 } from './migrations/1788652805000-PaymentAccounts.js';
import { ProductImageKey1788652805100 } from './migrations/1788652805100-ProductImageKey.js';
import { SalePhotos1788652805200 } from './migrations/1788652805200-SalePhotos.js';
import { RefreshFamilies1788652805300 } from './migrations/1788652805300-RefreshFamilies.js';
import { ReviewItemProductCreated1788652805400 } from './migrations/1788652805400-ReviewItemProductCreated.js';
import { PlatformTablesReadOnly1788652805500 } from './migrations/1788652805500-PlatformTablesReadOnly.js';
import { BooksStayRight1788652806500 } from './migrations/1788652806500-BooksStayRight.js';
import { CreditBillNamesMechanic1788652806600 } from './migrations/1788652806600-CreditBillNamesMechanic.js';

/** Static list — no glob, so it survives the dist/ build unchanged. Append new migrations here. */
export const MIGRATIONS = [
  InitialSchema1788652800000,
  RowLevelSecurity1788652800001,
  AuthSecurityDefinerAndAuditFix1788652800002,
  MovementsVoidType1788652800003,
  ReturnItemsCostAtSale1788652800004,
  CreditPaymentsMethodAndShift1788652800005,
  ReturnsShiftIndex1788652800006,
  ProductsPartNoCaseInsensitive1788652800007,
  AppRoleTransactionCeiling1788652802131,
  ImportJobs1788652802200,
  SingleOwnerRole1788652803001,
  OwnerReviewItems1788652803002,
  SyncPushColumns1788652803003,
  CustomersMechanicsSyncIndex1788652804000,
  AuditLogAppendOnly1788652804100,
  OwnerReviewItemsFixes1788652804200,
  ProductsSyncIndex1788652804300,
  ReviewItemReceiptRenumbered1788652804400,
  OwnerTempPassword1788652804500,
  PlatformAdminPasswordChangedAt1788652804600,
  ReviewItemQuoteConflict1788652804700,
  ReviewItemDrawerOverdrawnOffline1788652804800,
  EntityIdsToUuid1788652804900,
  PaymentAccounts1788652805000,
  ProductImageKey1788652805100,
  SalePhotos1788652805200,
  RefreshFamilies1788652805300,
  ReviewItemProductCreated1788652805400,
  PlatformTablesReadOnly1788652805500,
  BooksStayRight1788652806500,
  CreditBillNamesMechanic1788652806600,
];

/**
 * DataSource used only to run migrations. Connect as the table owner (`postgres`),
 * never as `pos_app`. `synchronize` is never true anywhere — the schema exists only
 * through these migrations, in every environment including tests (#15).
 */
export function createMigrationDataSource(url: string): DataSource {
  return new DataSource({
    type: 'postgres',
    url,
    synchronize: false,
    migrationsRun: false,
    migrationsTransactionMode: 'each',
    entities: [],
    migrations: MIGRATIONS,
    poolSize: 1,
  });
}

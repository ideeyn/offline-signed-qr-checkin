-- Conceptual SQL Server check-in procedure:
-- Per-user exclusive sp_getapplock mutex + post-lock timestamp refresh + rapid-scan debouncer + min dwell guard
-- Threshold values below are illustrative placeholders only.

CREATE PROCEDURE dbo.sp_checkin_qr (
    @site_id   VARCHAR(10),
    @user_uid  VARCHAR(36),
    @meta_a    TINYINT = 0,
    @meta_b    TINYINT = 0
)
AS BEGIN
    SET NOCOUNT ON;

    DECLARE @debounce_seconds  INT = 10;   -- example rapid-scan debounce threshold
    DECLARE @min_dwell_seconds INT = 120;  -- example minimum dwell before check-out
    DECLARE @lock_timeout_ms   INT = 2000; -- example mutex wait timeout

    BEGIN TRY
        DECLARE @lock_res VARCHAR(100) = 'checkin_' + @user_uid;
        DECLARE @lock_result INT;

        BEGIN TRAN;

        -- 1) Serialize concurrent scans for the same user (transaction-scoped mutex)
        EXEC @lock_result = sp_getapplock
            @Resource    = @lock_res,
            @LockMode    = 'Exclusive',
            @LockOwner   = 'Transaction',
            @LockTimeout = @lock_timeout_ms;

        IF @lock_result < 0
            RAISERROR('Concurrent scan in progress, retry', 16, 1);

        -- 2) Refresh server UTC time AFTER potential lock wait so debouncer math stays exact
        DECLARE @now_utc DATETIME = SYSUTCDATETIME();

        DECLARE @last_scan_at DATETIME = NULL;
        DECLARE @open_checkin_id BIGINT = NULL;
        DECLARE @open_checkin_at DATETIME = NULL;

        -- SARGable 1-row seek on (user_uid, id DESC): no CAST(... AS DATE), no midnight UTC boundary split
        SELECT TOP (1)
            @open_checkin_id = CASE WHEN check_out_at IS NULL THEN id ELSE NULL END,
            @open_checkin_at = check_in_at,
            @last_scan_at    = ISNULL(check_out_at, check_in_at)
        FROM dbo.t_checkin
        WHERE user_uid = @user_uid
        ORDER BY id DESC;

        -- 3) Guard clauses: rapid-scan debounce & minimum dwell
        IF @last_scan_at IS NOT NULL AND DATEDIFF(SECOND, @last_scan_at, @now_utc) < @debounce_seconds
            RAISERROR('Duplicate scan ignored (debounced)', 16, 1);

        IF @open_checkin_id IS NOT NULL AND DATEDIFF(SECOND, @open_checkin_at, @now_utc) < @min_dwell_seconds
            RAISERROR('Too early to check out', 16, 1);

        -- 4) Commit check-in or check-out atomically
        IF @open_checkin_id IS NULL
        BEGIN
            INSERT INTO dbo.t_checkin (site_id, user_uid, check_in_at, meta_a, meta_b)
            VALUES (@site_id, @user_uid, @now_utc, @meta_a, @meta_b);
        END
        ELSE
        BEGIN
            UPDATE dbo.t_checkin
            SET check_out_at = @now_utc
            WHERE id = @open_checkin_id;
        END

        COMMIT TRAN;

        SELECT CAST(1 AS BIT) AS is_success, 'OK' AS message, @now_utc AS processed_at;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        SELECT CAST(0 AS BIT) AS is_success, ERROR_MESSAGE() AS message, NULL AS processed_at;
    END CATCH
END

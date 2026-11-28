IF OBJECT_ID(N'dbo.Inventory', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Inventory (
        sku varchar(40) NOT NULL PRIMARY KEY,
        available int NOT NULL CHECK (available >= 0)
    );
END;

INSERT INTO dbo.Inventory (sku, available)
SELECT products.sku, 100000
FROM (VALUES ('field-headphones'), ('switch-keyboard'), ('arc-mouse'),
    ('pulse-speaker'), ('link-dock'), ('studio-desk-mat')) AS products(sku)
WHERE NOT EXISTS (SELECT 1 FROM dbo.Inventory AS i WHERE i.sku = products.sku);
GO

IF OBJECT_ID(N'dbo.Orders', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Orders (
        order_id uniqueidentifier NOT NULL PRIMARY KEY,
        sku varchar(40) NOT NULL REFERENCES dbo.Inventory(sku),
        quantity tinyint NOT NULL CHECK (quantity BETWEEN 1 AND 5),
        accepted_region varchar(32) NOT NULL,
        recorded_at datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME(),
        items_json nvarchar(2048) NULL
    );
END;

-- Preserve existing single-product orders during schema upgrades.
IF COL_LENGTH(N'dbo.Orders', N'items_json') IS NULL
    ALTER TABLE dbo.Orders ADD items_json nvarchar(2048) NULL;
GO

CREATE OR ALTER PROCEDURE dbo.PlaceCart
    @order_id uniqueidentifier,
    @items_json nvarchar(2048),
    @accepted_region varchar(32)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @items table (sku varchar(40) NOT NULL PRIMARY KEY, quantity tinyint NOT NULL);
    INSERT INTO @items (sku, quantity)
        SELECT sku, quantity FROM OPENJSON(@items_json)
        WITH (sku varchar(40) '$.sku', quantity tinyint '$.quantity');
    DECLARE @item_count int = @@ROWCOUNT;
    IF @item_count NOT BETWEEN 1 AND 6 OR EXISTS (SELECT 1 FROM @items WHERE quantity NOT BETWEEN 1 AND 5)
        THROW 51005, 'Invalid checkout items.', 1;

    DECLARE @canonical nvarchar(2048) = (SELECT sku, quantity FROM @items ORDER BY sku FOR JSON PATH);
    DECLARE @existing_sku varchar(40), @existing_quantity tinyint, @existing_items nvarchar(2048);
    DECLARE @lock_result int, @replayed bit = 0;
    DECLARE @lock_name nvarchar(255) = CONCAT(N'order:', CONVERT(nvarchar(36), @order_id));

    BEGIN TRY
        BEGIN TRANSACTION;
        EXEC @lock_result = sys.sp_getapplock
            @Resource = @lock_name, @LockMode = 'Exclusive',
            @LockOwner = 'Transaction', @LockTimeout = 3500;
        IF @lock_result < 0
            THROW 51003, 'Could not acquire checkout lock. Retry with the same order ID.', 1;

        SELECT @existing_sku = sku, @existing_quantity = quantity, @existing_items = items_json
            FROM dbo.Orders WHERE order_id = @order_id;

        IF @existing_sku IS NOT NULL
        BEGIN
            IF @existing_items IS NULL
                SET @existing_items = (SELECT @existing_sku AS sku, @existing_quantity AS quantity FOR JSON PATH);
            IF @existing_items <> @canonical
                THROW 51001, 'Order ID already belongs to a different checkout.', 1;
            SET @replayed = 1;
        END
        ELSE
        BEGIN
            UPDATE inventory
                SET available = inventory.available - items.quantity
                FROM dbo.Inventory AS inventory
                INNER JOIN @items AS items ON inventory.sku = items.sku
                WHERE inventory.available >= items.quantity;
            IF @@ROWCOUNT <> @item_count
                THROW 51002, 'Insufficient inventory.', 1;

            INSERT INTO dbo.Orders (order_id, sku, quantity, accepted_region, items_json)
                SELECT TOP (1) @order_id, sku, quantity, @accepted_region, @canonical
                FROM @items ORDER BY sku;
        END;

        COMMIT TRANSACTION;

        SELECT order_id, sku, quantity, accepted_region, recorded_at, items_json, @replayed AS replayed
            FROM dbo.Orders WHERE order_id = @order_id;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.PlaceOrder
    @order_id uniqueidentifier,
    @sku varchar(40),
    @quantity tinyint,
    @accepted_region varchar(32)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @items_json nvarchar(2048) = (SELECT @sku AS sku, @quantity AS quantity FOR JSON PATH);
    EXEC dbo.PlaceCart @order_id, @items_json, @accepted_region;
END;
GO

CREATE OR ALTER PROCEDURE dbo.GetOrder @order_id uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    SELECT order_id, sku, quantity, accepted_region, recorded_at, items_json
        FROM dbo.Orders WHERE order_id = @order_id;
END;
GO

CREATE OR ALTER PROCEDURE dbo.CheckoutReady
AS
BEGIN
    SET NOCOUNT ON;
    SELECT CONVERT(bit, CASE WHEN DATABASEPROPERTYEX(DB_NAME(), 'Updateability') = 'READ_WRITE'
        THEN 1 ELSE 0 END) AS write_ready;
END;
GO

IF DATABASE_PRINCIPAL_ID(N'checkout_runtime') IS NULL CREATE ROLE checkout_runtime;

GRANT EXECUTE ON OBJECT::dbo.PlaceCart TO checkout_runtime;
GRANT EXECUTE ON OBJECT::dbo.PlaceOrder TO checkout_runtime;
GRANT EXECUTE ON OBJECT::dbo.GetOrder TO checkout_runtime;
GRANT EXECUTE ON OBJECT::dbo.CheckoutReady TO checkout_runtime;
GO

-- =========================================================================
-- SCRIPT DE IMPLEMENTACIÓN DE TRIGGERS
-- BASES DE DATOS: NORTHWIND Y PUBS
-- =========================================================================

-- =========================================================================
-- 1. BASE DE DATOS NORTHWIND
-- =========================================================================

-- TRIGGER 1: Evitar eliminar producto con órdenes activas
CREATE TRIGGER trg_PrevenirEliminarProducto
ON Products
INSTEAD OF DELETE
AS
BEGIN
    IF EXISTS (
        SELECT 1
        FROM [Order Details] od
        INNER JOIN deleted d ON od.ProductID = d.ProductID
    )
    BEGIN
        RAISERROR('No se puede eliminar: el producto tiene órdenes activas.', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END;

    DELETE FROM Products
    WHERE ProductID IN (SELECT ProductID FROM deleted);
END;
GO

-- TRIGGER 2: Actualizar stock al insertar una orden
CREATE TRIGGER trg_DescontarStock
ON [Order Details]
AFTER INSERT
AS
BEGIN
    UPDATE Products
    SET UnitsInStock = p.UnitsInStock - i.Quantity
    FROM Products p
    INNER JOIN inserted i ON p.ProductID = i.ProductID;

    IF EXISTS (
        SELECT 1 FROM Products p
        INNER JOIN inserted i ON p.ProductID = i.ProductID
        WHERE p.UnitsInStock < 0
    )
    BEGIN
        RAISERROR('Stock insuficiente para uno o más productos.', 16, 1);
        ROLLBACK TRANSACTION;
    END
END;
GO

-- TRIGGER 3: Auditoría de cambios en precios de productos
-- Crear la tabla de auditoría primero
CREATE TABLE AuditoriaPrecios (
    AuditoriaID INT IDENTITY(1,1) PRIMARY KEY,
    ProductID INT,
    ProductName NVARCHAR(100),
    PrecioAnterior MONEY,
    PrecioNuevo MONEY,
    FechaCambio DATETIME DEFAULT GETDATE()
);
GO

-- Trigger de Auditoría
CREATE TRIGGER trg_AuditarPrecio
ON Products
AFTER UPDATE
AS
BEGIN
    IF UPDATE(UnitPrice)
    BEGIN
        INSERT INTO AuditoriaPrecios (ProductID, ProductName, PrecioAnterior, PrecioNuevo)
        SELECT
            i.ProductID,
            i.ProductName,
            d.UnitPrice,
            i.UnitPrice
        FROM inserted i
        INNER JOIN deleted d ON i.ProductID = d.ProductID
        WHERE i.UnitPrice <> d.UnitPrice;
    END
END;
GO

-- TRIGGER 4: Validar que el precio unitario no sea negativo
IF EXISTS (SELECT * FROM sysobjects WHERE name='trg_ValidarPrecio' AND xtype='TR')
    DROP TRIGGER trg_ValidarPrecio
GO

CREATE TRIGGER trg_ValidarPrecio
ON Products
AFTER INSERT, UPDATE
AS
BEGIN
    IF EXISTS (
        SELECT 1 FROM inserted
        WHERE UnitPrice <= 0
    )
    BEGIN
        RAISERROR('El precio unitario debe ser mayor que cero.', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END
END;
GO

-- TRIGGER 5: Registrar log de órdenes eliminadas
-- Crear tabla de log si no existe
IF NOT EXISTS (SELECT * FROM sysobjects WHERE name='LogOrdenesEliminadas' AND xtype='U')
BEGIN
    CREATE TABLE LogOrdenesEliminadas (
        LogID INT IDENTITY(1,1) PRIMARY KEY,
        OrderID INT,
        CustomerID NCHAR(5),
        OrderDate DATETIME,
        FechaEliminacion DATETIME DEFAULT GETDATE()
    );
END
GO

IF EXISTS (SELECT * FROM sysobjects WHERE name='trg_LogEliminarOrden' AND xtype='TR')
    DROP TRIGGER trg_LogEliminarOrden
GO

CREATE TRIGGER trg_LogEliminarOrden
ON Orders
AFTER DELETE
AS
BEGIN
    INSERT INTO LogOrdenesEliminadas (OrderID, CustomerID, OrderDate)
    SELECT
        OrderID,
        CustomerID,
        OrderDate
    FROM deleted;
END;
GO


-- =========================================================================
-- 2. BASE DE DATOS PUBS
-- =========================================================================

USE pubs;
GO

-- TRIGGER 1: Cálculo e Incentivo de Regalías según Volumen de Venta
CREATE OR ALTER TRIGGER TR_Pubs_ActualizarRoyalty
ON sales
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;

    UPDATE t
    SET t.royalty = t.royalty + 5
    FROM titles t
    JOIN inserted i ON t.title_id = i.title_id
    WHERE i.qty > 50;

    PRINT 'Triggers Info: Proceso de regalías actualizado para ventas mayoristas.';
END;
GO

-- TRIGGER 2: Bitácora Histórica de Cambios de Precios y Regalías de Libros
-- Crear tabla de auditoría si no existe
IF OBJECT_ID('Aud_CambiosPrecios', 'U') IS NULL
BEGIN
    CREATE TABLE Aud_CambiosPrecios (
        LogID INT IDENTITY(1,1) PRIMARY KEY,
        TitleID VARCHAR(6) NOT NULL,
        PrecioAnterior MONEY,
        PrecioNuevo MONEY,
        RoyaltyAnterior INT,
        RoyaltyNuevo INT,
        FechaModificacion DATETIME DEFAULT GETDATE(),
        UsuarioSistema VARCHAR(100) DEFAULT SYSTEM_USER
    );
END;
GO

-- Trigger de auditoría
CREATE OR ALTER TRIGGER TR_Pubs_AuditarPrecios
ON titles
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF UPDATE(price) OR UPDATE(royalty)
    BEGIN
        INSERT INTO Aud_CambiosPrecios (TitleID, PrecioAnterior, PrecioNuevo, RoyaltyAnterior, RoyaltyNuevo)
        SELECT
            d.title_id,
            d.price,
            i.price,
            d.royalty,
            i.royalty
        FROM deleted d
        JOIN inserted i ON d.title_id = i.title_id
        WHERE d.price <> i.price OR d.royalty <> i.royalty;
    END
END;
GO

-- TRIGGER 3: Restricción de Fechas Futuras en Publicaciones
CREATE OR ALTER TRIGGER TR_Pubs_ValidarFechaPublicacion
ON titles
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF EXISTS (
        SELECT 1 FROM inserted
        WHERE pubdate > DATEADD(year, 1, GETDATE())
    )
    BEGIN
        RAISERROR ('Error Editorial: No se permiten fechas de publicación superiores a un año en el futuro.', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END
END;
GO

-- TRIGGER 4: Control de Calidad y Límite de Precios en Catálogo
CREATE OR ALTER TRIGGER TR_Pubs_ValidarPrecioMaximo
ON titles
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF EXISTS (
        SELECT 1 FROM inserted WHERE price > 100.00
    )
    BEGIN
        RAISERROR ('Control de Calidad: Error de digitación. El precio no puede superar los $100 dólares.', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END
END;
GO

-- TRIGGER 5: Vista Inmutable y Seguridad perimetral de Tiendas
-- Crear la vista primero
CREATE OR ALTER VIEW Vw_DirectorioTiendas AS
SELECT stor_id, stor_name, city, state FROM stores;
GO

-- Trigger INSTEAD OF sobre la vista
CREATE OR ALTER TRIGGER TR_Pubs_ProtegerIdTienda
ON Vw_DirectorioTiendas
INSTEAD OF UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF UPDATE(stor_id)
    BEGIN
        RAISERROR ('Seguridad de TI: El identificador corporativo (stor_id) es inmutable y no se puede modificar.', 16, 1);
        RETURN;
    END

    UPDATE s
    SET s.stor_name = i.stor_name,
        s.city = i.city,
        s.state = i.state
    FROM stores s
    JOIN inserted i ON s.stor_id = i.stor_id;

    PRINT 'Triggers Info: Datos de la sucursal actualizados exitosamente.';
END;
GO

SET SERVEROUTPUT ON;

-- Parametrizacion variable Bind para el periodo (Año de proceso)
VARIABLE b_anno NUMBER;
EXEC :b_anno := 2025; 

DECLARE
    --  Varray que Almacena los códigos de transacción 
    TYPE t_tipos_transac IS VARRAY(2) OF NUMBER;
    v_tipos t_tipos_transac := t_tipos_transac(102, 103);

    -- Registro PL/SQL Para manejar los acumuladores de resumen por periodo
    TYPE r_resumen IS RECORD (
        monto_total    NUMBER(12) := 0,
        aporte_total   NUMBER(12) := 0
    );
    v_rec_av  r_resumen;
    v_rec_sav r_resumen;

    -- Cursores explicitos
    -- Cursor 1: Obtiene los meses que tienen transacciones en el año solicitado 
    CURSOR c_periodos IS
        SELECT DISTINCT EXTRACT(MONTH FROM fecha_transaccion) as mes
        FROM TRANSACCION_TARJETA_CLIENTE
        WHERE EXTRACT(YEAR FROM fecha_transaccion) = :b_anno
        ORDER BY 1 ASC; -- Orden ascendente

    -- Cursor 2: Cursor con Parámetro para obtener el detalle de un mes específico
    CURSOR c_detalle(p_mes NUMBER) IS
        SELECT cli.numrun, cli.dvrun, tar.nro_tarjeta, 
               tra.nro_transaccion, tra.fecha_transaccion, 
               tpt.nombre_tptran_tarjeta AS tipo,
               tra.monto_transaccion, tra.cod_tptran_tarjeta
        FROM CLIENTE cli
        JOIN TARJETA_CLIENTE tar ON cli.numrun = tar.numrun
        JOIN TRANSACCION_TARJETA_CLIENTE tra ON tar.nro_tarjeta = tra.nro_tarjeta
        JOIN TIPO_TRANSACCION_TARJETA tpt ON tra.cod_tptran_tarjeta = tpt.cod_tptran_tarjeta
        WHERE EXTRACT(MONTH FROM tra.fecha_transaccion) = p_mes
          AND EXTRACT(YEAR FROM tra.fecha_transaccion) = :b_anno
          AND tra.cod_tptran_tarjeta IN (v_tipos(1), v_tipos(2))
        ORDER BY tra.fecha_transaccion ASC, cli.numrun ASC; -- Orden pedido 

    -- Excepciones
    e_no_tramos EXCEPTION; -- Definida por el usuario
    e_null_val  EXCEPTION; -- No predefinida
    PRAGMA EXCEPTION_INIT(e_null_val, -1400); -- Error ORA-01400 (Inserción de nulos)

    -- Contadores para confirmación 
    v_total_esperado NUMBER;
    v_total_procesado NUMBER := 0;
    
    v_porc_aporte    NUMBER;
    v_aporte_calc    NUMBER;
    v_mes_anno_txt   VARCHAR2(6);

BEGIN
    -- Truncar tablas en tiempo de ejecución para asegurar limpieza y repetibilidad
    EXECUTE IMMEDIATE 'TRUNCATE TABLE DETALLE_APORTE_SBIF';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE RESUMEN_APORTE_SBIF';

    -- Calculo de registros totales esperados para validar el COMMIT final
    SELECT COUNT(*) INTO v_total_esperado
    FROM TRANSACCION_TARJETA_CLIENTE
    WHERE EXTRACT(YEAR FROM fecha_transaccion) = :b_anno
      AND cod_tptran_tarjeta IN (102, 103);

    -- Procesamiento de periodos encontrados
    FOR r_mes IN c_periodos LOOP
        -- Reinicio de acumuladores en el registro para cada nuevo mes
        v_rec_av.monto_total := 0; v_rec_av.aporte_total := 0;
        v_rec_sav.monto_total := 0; v_rec_sav.aporte_total := 0;
        v_mes_anno_txt := LPAD(r_mes.mes, 2, '0') || :b_anno;

        -- Procesamiento de detalle mediante cursor con parametro
        FOR reg IN c_detalle(r_mes.mes) LOOP
            
            -- Calculo PL/SQL: Determinación del porcentaje de aporte 
            BEGIN
                SELECT porc_aporte_sbif INTO v_porc_aporte
                FROM TRAMO_APORTE_SBIF
                WHERE reg.monto_transaccion BETWEEN tramo_inf_av_sav AND tramo_sup_av_sav;
                
                -- Uso de excepción definida por el usuario
                IF v_porc_aporte IS NULL THEN RAISE e_no_tramos; END IF;

            EXCEPTION
                WHEN NO_DATA_FOUND THEN 
                    v_porc_aporte := 0;
                WHEN e_no_tramos THEN 
                    v_porc_aporte := 0;
            END;

            v_aporte_calc := ROUND(reg.monto_transaccion * (v_porc_aporte / 100));

            -- Acumulacion manual en variables del Registro 
            IF reg.cod_tptran_tarjeta = 102 THEN
                v_rec_av.monto_total := v_rec_av.monto_total + reg.monto_transaccion;
                v_rec_av.aporte_total := v_rec_av.aporte_total + v_aporte_calc;
            ELSE
                v_rec_sav.monto_total := v_rec_sav.monto_total + reg.monto_transaccion;
                v_rec_sav.aporte_total := v_rec_sav.aporte_total + v_aporte_calc;
            END IF;

            -- Insercion en tabla DETALLE_APORTE_SBIF
            INSERT INTO DETALLE_APORTE_SBIF VALUES (
                reg.numrun, reg.dvrun, reg.nro_tarjeta, reg.nro_transaccion, 
                reg.fecha_transaccion, reg.tipo, reg.monto_transaccion, v_aporte_calc
            );
            
            v_total_procesado := v_total_procesado + 1;
        END LOOP;

        -- Insercion en RESUMEN_APORTE_SBIF usando acumuladores del Registro
        IF v_rec_av.monto_total > 0 THEN
            INSERT INTO RESUMEN_APORTE_SBIF VALUES (v_mes_anno_txt, 'Avance en Efectivo', v_rec_av.monto_total, v_rec_av.aporte_total);
        END IF;
        
        IF v_rec_sav.monto_total > 0 THEN
            INSERT INTO RESUMEN_APORTE_SBIF VALUES (v_mes_anno_txt, 'Súper Avance en Efectivo', v_rec_sav.monto_total, v_rec_sav.aporte_total);
        END IF;

    END LOOP;

    -- Confirmacion controlada (COMMIT o ROLLBACK)
    IF v_total_procesado = v_total_esperado AND v_total_esperado > 0 THEN
        COMMIT;
        DBMS_OUTPUT.PUT_LINE('PROCESO FINALIZADO CON EXITO.');
        DBMS_OUTPUT.PUT_LINE('Registros procesados: ' || v_total_procesado);
    ELSE
        ROLLBACK;
        DBMS_OUTPUT.PUT_LINE('ATENCION: No se encontraron registros para el año ' || :b_anno);
    END IF;

EXCEPTION
    WHEN e_null_val THEN -- No predefinida
        DBMS_OUTPUT.PUT_LINE('Error Critico: Intento de insertar valores nulos.');
        ROLLBACK;
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('Error inesperado: ' || SQLERRM);
        ROLLBACK;
END;
/

-- CONSULTAS FINALES 
SELECT * FROM DETALLE_APORTE_SBIF;
SELECT * FROM RESUMEN_APORTE_SBIF;